# Rocky Linux 10 bootc images

Hardened, layered [bootc](https://containers.github.io/bootc/) images for Rocky Linux 10:
FIPS 140 crypto policy and boot, SELinux enforcing, `fapolicyd`, DISA STIG
remediation and scanning with [stigctl](https://github.com/banglin82/stigctl) (RHEL 10 STIG V1R3), and an SSSD / Kerberos / smartcard identity stack.

## Layering

```
git.resf.org/sig_containers/rocky-bootc:10      upstream base (override with BASE_IMAGE)
  └── base          rocky10-bootc-base          FIPS, SELinux, fapolicyd, STIG, SSSD/krb5/smartcard, aiadmin bootstrap user
        ├── server        rocky10-bootc-server        headless, podman/skopeo/buildah, firewalld (ssh only)
        ├── kiosk         rocky10-bootc-kiosk         GNOME Kiosk + Firefox thin client for web VDI (see images/kiosk/README.md)
        └── desktop       rocky10-bootc-desktop       GNOME/GDM, smartcard login, dconf lockdowns, stig_gui profile
              ├── engineering   rocky10-bootc-engineering   VS Code, Python 3.12 + pip, toolchain, scoped fapolicyd rules
              └── desktop-nvidia       desktop + NVIDIA driver (prebuilt kmod, FIPS initramfs)
                    └── engineering-nvidia   desktop-nvidia + the engineering toolchain
```

Details: [docs/architecture.md](docs/architecture.md).

## Documentation

| Document | Content |
|---|---|
| [docs/user-guide.md](docs/user-guide.md) | Build, install, operate and audit the images end to end |
| [docs/contributing.md](docs/contributing.md) | Add software, devices, drivers, flavors and STIG policy |
| [docs/architecture.md](docs/architecture.md) | OCI layering, `/usr`, `/etc`, `/var` semantics |
| [docs/base-tools.md](docs/base-tools.md) | Tools and versions per flavor |
| [docs/nvidia.md](docs/nvidia.md) | NVIDIA flavors, Secure Boot signing |
| [docs/elastic-agent.md](docs/elastic-agent.md) | Elastic Agent FIPS and Fleet enrolment |
| [docs/stig-exceptions.md](docs/stig-exceptions.md) | STIG profiles and approved exceptions |
| [docs/signing-and-cicd.md](docs/signing-and-cicd.md) | cosign signing, CI/CD, baseline approval gate |

## Quickstart

Requirements: rootless Podman, `make`, network access to `git.resf.org` and the Rocky mirrors.

```bash
make help
make all                 # base -> server, kiosk, desktop -> engineering
make kiosk KIOSK_VDI_URL=https://vdi.corp.example   # thin client
make desktop-nvidia      # NVIDIA GPU workstation (see docs/nvidia.md; NVIDIA_FLAVOR, MOK_KEY_FILE/MOK_CERT_FILE)
make base                # a single flavor (parents are built first)
make lint                # bootc container lint + FIPS/SELinux/fapolicyd/SSH/identity checks
make scan-base           # stigctl STIG scan, reports in reports/
```

Images are tagged `localhost/rocky10-bootc-<flavor>:latest`. Override with
`REGISTRY`, `IMAGE_PREFIX`, `TAG`, `BASE_IMAGE`, `PODMAN`.

### Disk images and installer ISOs

[bootc-image-builder](https://github.com/osbuild/bootc-image-builder) needs rootful Podman (`sudo`); blueprints live in `disk-configs/`.
Output goes to `output/<flavor>-<type>/`.

```bash
make iso-desktop         # bare-metal USB/BMC installer: STIG LVM + LUKS2 + mount options + fips=1
make raw-kiosk           # raw disk image to flash onto a thin-client SSD
make disk-workstation    # qcow2 of the desktop image for VM testing (DISK_TYPE=raw|iso also works)
```

`iso-<flavor>` and `raw-<flavor>` exist for `server`, `kiosk`, `desktop`, `desktop-nvidia`, `engineering` and `engineering-nvidia`. The ISO's initial LUKS2 passphrase is the bootstrap default `ChangeMe-Initial-LUKS!`, so installs are unattended. **Rotate it right after first boot** (`sudo cryptsetup luksChangeKey /dev/<luks-partition>`, optionally bind to TPM2). Override at build time with `LUKS_PASSPHRASE=...` or `LUKS_PASSPHRASE_FILE=...`, or use `LUKS_PASSPHRASE=prompt` for an interactive Anaconda prompt.
After installing, follow a registry for updates with `sudo bootc switch <registry>/rocky10-bootc-<flavor>:<tag>`.

## Elastic Agent

`base` (and therefore every flavor) includes the Elastic Agent FIPS distribution (`ELASTIC_AGENT_VERSION`, default 9.6.0),
verified at build time and packaged under `/usr/libexec/elastic-agent`. Enrol it in Fleet after boot; see [docs/elastic-agent.md](docs/elastic-agent.md).

`base` also ships the Smallstep Agent (`desktop` adds Smallstep Agent Desktop), Tetragon (as a Podman Quadlet), rootless Podman, git, `kubectl` with krew/kubelogin, Flux v2, OpenBao, OpenTofu, talosctl, omnictl and Lmod; the
`desktop` flavor family adds the official `rocky-backgrounds` plus a user-changeable organisation default wallpaper (slot: `images/desktop/config/usr/share/backgrounds/custom/default.svg`, `custom-wallpaper.xml`, `db/local.d/25-custom-background`), the GNOME classification banner (`images/desktop/config/etc/dconf/db/local.d/20-classification-banner`), Podman Desktop, `jq`, `yq` and `gh`. See [docs/base-tools.md](docs/base-tools.md) for versions and variables.

## Image size

`CI_BUILD=1 make all` builds without intermediate layers, squashes `base` into one layer and each derived flavor's own changes into one layer, and prunes builder stages
(`SQUASH_BASE`, `SQUASH_DERIVED`, `BUILD_LAYERS`, `PRUNE_BUILDERS` tune this individually). See [docs/signing-and-cicd.md](docs/signing-and-cicd.md).

## Customisation without editing Containerfiles

| Drop into | What happens at build time |
|---|---|
| `common/certs/*.crt, *.pem` | installed as CA anchors, `update-ca-trust extract` |
| `common/gpg-keys/*.asc, *.gpg, *.key` | copied to `/etc/pki/rpm-gpg/`, `rpm --import` |
| `common/repos/*.repo` | copied to `/etc/yum.repos.d/`; build fails if `gpgcheck` is not 1 |
| `common/config/` | overlaid onto `/` (sshd, sudoers, sysctl, fapolicyd, krb5, sssd, containers policy) |

Build scripts and these directories are bind-mounted during `RUN` steps and never
end up in image layers.

## Initial `aiadmin` credentials

`aiadmin` (wheel) is the bootstrap administrator. By default it gets the bootstrap password `Pa$$word123456`
(SHA-512 hashed at build time; password aging is set to the STIG values without forcing an immediate change), so
**rotate it right after first boot** with `sudo passwd aiadmin`. Root is locked and cannot log in over SSH.
Override or lock it without committing secrets:

```bash
make base ADMIN_SSH_KEY_FILE=~/.ssh/id_ed25519.pub
ADMIN_PASSWORD_HASH="$(openssl passwd -6)" make base   # custom hash; change forced at first login
ADMIN_PASSWORD_HASH=lock make base                     # no password login (SSH key only)
```

or put keys in `common/admin/authorized_keys` (gitignored). See [common/admin/README.md](common/admin/README.md).

## STIG compliance

The RHEL 10 STIG (`rhel10:v1r3`) is applied at build time with `stigctl apply` using the booted-host profiles in `common/stig/profiles/`, and images are scanned
offline with `stigctl scan` using the image profiles (`make scan`). Approved exceptions (Rocky vs RHEL, USBGuard, GUI roles, and checks a container cannot evaluate)
live in `common/stig/exceptions.yaml` and are documented in [docs/stig-exceptions.md](docs/stig-exceptions.md). `stigctl`, its baseline, the profiles and the exceptions are
installed in every image, so a booted host can run `sudo stigctl --content-root /usr/share/stigctl scan rhel10:v1r3 --profile bootc-host-<server|desktop|kiosk>`.
To also write DISA STIG Viewer 3 checklists (`reports/<flavor>.cklb`), place the DISA XCCDF at `common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml` or set `STIG_XCCDF_FILE`.
Smartcard-only login is intentionally enabled *after* enrolment so the bootstrap `aiadmin` works first.

## STIG scan reports

`make scan-<flavor>` / `make scan` write `<flavor>-stigctl.json`, `<flavor>-junit.xml`, `<flavor>-summary.json`, `<flavor>-packages.json` (and `<flavor>.cklb` when the XCCDF is available) to `reports/` (`REPORTS_DIR` to change it).
`STIG_MAX_FAILS=<n>` / `STIG_STRICT=1` make the scan fail CI above a threshold after all reports are written (`OSCAP_MAX_FAILS` / `OSCAP_STRICT` still work as aliases). The Harness template
`ci/harness-pipeline.yaml` (self-hosted Kubernetes, `KubernetesDirect`) publishes the JUnit files natively. Details in [docs/signing-and-cicd.md](docs/signing-and-cicd.md).

## STIG baseline comparison

`make scan` also exports RPM manifests (`reports/<flavor>-packages.json`); `make compare-packages`, `make pkg-baseline`, `make compare-changes` (STIG + packages) and
`make update-baselines` work against `common/packages/baselines/` (`PKG_BASELINE_DIR`). In Harness, new STIG findings or package changes trigger one approval gate
(with a commented `JiraCreate` hook).

`make compare-stig` compares the latest scans in `reports/` with the accepted findings in `common/stig/baselines/` (`STIG_BASELINE_DIR`) and exits 3 on new
findings; `make scan stig-baseline` records a new baseline after review. In Harness (`ci/harness-pipeline.yaml`) new findings trigger an approval gate before
images are signed and the baseline is promoted. See [docs/signing-and-cicd.md](docs/signing-and-cicd.md).

## CI/CD and signing

`ci/` contains GitHub Actions and GitLab CI pipelines that build the DAG, lint, publish
STIG scan reports and sign pushed digests with cosign (keyless OIDC or KMS/key based).
Hosts enforce signatures through `/etc/containers/policy.json`; see
[docs/signing-and-cicd.md](docs/signing-and-cicd.md).
