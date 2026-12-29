# Contributing and customization guide

How to change this repository: add software, devices and drivers, flavors, and STIG policy. For how the images are built and operated see [user-guide.md](user-guide.md); for the layering rationale see [architecture.md](architecture.md).

## 1. Invariants for every contribution

- `/usr` is immutable at runtime; `/var` and `/boot` stay empty inside the image. Every flavor ends with `common/scripts/finalize-image.sh <flavor>` followed by `bootc container lint --fatal-warnings`. If lint fails, remove the leftover in the step that created it instead of adding a lint skip.
- Every executable on the host is RPM-owned and lives under `/usr`. `fapolicyd` trusts files through the RPM database, so loose binaries (`/usr/local/bin`, `/opt`, `curl | bash`, `pip install` into the system) are blocked and unmaintainable. RPMs must not ship files under `/var` or `/usr/local`.
- Every repository uses `gpgcheck=1` with a pinned key (fingerprint verified at build time, as in `common/scripts/install-nvidia-repo.sh` and `install-kubectl.sh`). Every downloaded tarball or binary verifies a SHA-256 or SHA-512 checksum or a GPG signature before use. `install-custom-trust.sh` fails the build for a `.repo` with `gpgcheck=0`.
- FIPS stays on: no downgrade of the crypto policy, no software that needs non-FIPS algorithms. SELinux stays `enforcing`; fix labels or ship a small module rather than disabling it.
- No secrets in git. Credentials go through Podman build secrets (`ADMIN_SSH_KEY_FILE`, `ADMIN_PASSWORD_HASH`, `MOK_KEY_FILE`, `MOK_CERT_FILE`). `.gitignore` already excludes `common/admin/authorized_keys`, `*.key`, `*.pem`, `*.local.env` and `common/stig/source/*`.
- Layer discipline: put a dependency in the lowest DAG node that needs it for all children. Do not repeat remediation: `common/scripts/apply-stig.sh` runs only in `base` (`bootc-host-server`), `desktop` (`bootc-host-desktop`) and `kiosk` (`bootc-host-kiosk`); `server`, `desktop-nvidia`, `engineering` and `engineering-nvidia` inherit it.
- After `dnf install` always `dnf clean all` and remove `/var/cache/dnf`, `/var/log/dnf*`, `/var/log/hawkey.log`, `/var/lib/dnf/history*` in the same `RUN`. Use `--setopt=install_weak_deps=False` unless you need weak dependencies.

## 2. Zero-edit drop-ins

These need no Containerfile change; rebuild `base` (and children).

| Drop into | Effect |
|---|---|
| `common/certs/*.crt`, `*.pem` | Installed as CA anchors, `update-ca-trust extract` (`install-custom-trust.sh`) |
| `common/gpg-keys/*.asc`, `*.gpg`, `*.key` | Copied to `/etc/pki/rpm-gpg/`, `rpm --import` |
| `common/repos/*.repo` | Copied to `/etc/yum.repos.d/`; build fails unless `gpgcheck=1` |
| `common/config/` | Overlay onto `/` in `base` (`install-config.sh`) |
| `images/desktop/config/` | Desktop overlay: dconf (`etc/dconf/db/local.d`, `locks`, `profile`), wallpaper (`usr/share/backgrounds/custom/default.svg`, `usr/share/gnome-background-properties/custom-wallpaper.xml`, `25-custom-background`), classification banner (`20-classification-banner`) |
| `images/engineering/config/` | Engineering overlay: `etc/fapolicyd/rules.d/30-engineering.rules`, `etc/yum.repos.d/vscode.repo` |
| `images/kiosk/config/` | Kiosk session, dconf and units |

`install-config.sh <overlay> [kargs-dir]` copies the overlay with `cp -a --no-preserve=ownership`, sets `root:root` ownership and modes only on files that came from the overlay (`0644` for sshd, fapolicyd, sysctl and krb5 drop-ins, `0600` for sssd drop-ins, `0440` for the sudoers file), and leaves RPM-owned files in the same directories untouched. This matters: the STIG sets modes on `40-redhat-crypto-policies.conf` and `50-redhat.conf` in `/etc/ssh/sshd_config.d/`, and a blanket `chmod` would reintroduce a finding. If a second argument is given, `*.toml` files from that directory are installed to `/usr/lib/bootc/kargs.d/`.

To swap the default wallpaper, replace `default.svg` (or add a PNG/JPG and update the URI in `25-custom-background` and `custom-wallpaper.xml`). Do not add a dconf lock for `org/gnome/desktop/background`; the wallpaper is intentionally user-changeable.

## 3. Adding software

Pick the flavor by audience: `base` only for what every host needs (including servers and kiosks); `server`, `kiosk`, `desktop` for role-specific software; `engineering` (or the shared `common/scripts/install-engineering.sh`) for developer tools.

### Pattern 1: Rocky or internal signed RPM repository

1. If the package is in Rocky BaseOS, AppStream or Extras, add it to the `dnf -y install` list of the right Containerfile (for example `images/server/Containerfile`).
2. If it comes from an external repository, add the `.repo` (with `gpgcheck=1`, `gpgkey=file:///etc/pki/rpm-gpg/<key>`) and import a key whose fingerprint you verify, following `common/scripts/install-nvidia-repo.sh`. For organisation-wide repositories use `common/repos/` and `common/gpg-keys/` instead.
3. EPEL packages: install `epel-release`, install the packages (`--enablerepo=crb` if needed), then remove `epel-release` in the same `RUN`, as `images/desktop/Containerfile` does for `yq` and `gh`. `epel-release` must not remain (`scripts/lint.sh` checks it).
4. Example:

   ```dockerfile
   RUN dnf -y install --setopt=install_weak_deps=False tcpdump \
       && dnf clean all \
       && rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log /var/lib/dnf/history*
   ```
5. Add an assertion to `scripts/lint.sh` if the software is part of the contract, build, run `make lint-<flavor>`, then `make scan-<flavor> compare-packages` and review `reports/pkg-diff.md`.

### Pattern 2: upstream binary or tarball without an RPM

Package it into an RPM in a throwaway `pkg-builder` stage so the binary is RPM-owned and the builder tooling never reaches the image. Models: `common/scripts/build-base-cli-tools-rpm.sh` (several static binaries), `build-stigctl-rpm.sh` (single tool with content), `build-podman-desktop-rpm.sh` (application tree).

1. Write `common/scripts/build-<tool>-rpm.sh` with `set -euo pipefail`, env vars `<TOOL>_VERSION` and `OUT=${OUT:-/out}`, downloads with `curl --retry 3 --retry-all-errors --connect-timeout 30 --max-time 600 --fail --silent --show-error --location --proto '=https'`, and checksum verification (`sha256sum` for 64 hex characters, `sha512sum` for 128; some `.sha256` files hold only the hash).
2. Build the RPM with `rpmbuild -bb`. Spec hygiene: `%global debug_package %{nil}`, `%global __os_install_post %{nil}`, `%global _build_id_links none`, `AutoReqProv: no`, `BuildArch: x86_64`, binaries `0755` in `/usr/bin` or an application tree in `/usr/libexec/<tool>`, no files under `/var` or `/usr/local` (the scripts fail the build if they find any). Write the file list to the spec explicitly.
3. In `images/base/Containerfile` add `ARG <TOOL>_VERSION=<default>` in the `pkg-builder` stage with its own `RUN --mount=type=bind,source=common/scripts,target=/run/build-scripts,ro /run/build-scripts/build-<tool>-rpm.sh`, so each RPM caches independently. For a desktop-only tool use `desktop-pkg-builder` in `images/desktop/Containerfile`.
4. Install the RPM in the final stage by adding `/run/pkg-out/<tool>.rpm` to the `dnf -y install --setopt=install_weak_deps=False --setopt=localpkg_gpgcheck=0 ...` step (`/etc/dnf/dnf.conf` keeps `localpkg_gpgcheck=1`; the option applies to that transaction only). Desktop uses `/run/desktop-pkg-out/`.
5. Pass the version through: add `<TOOL>_VERSION ?= <default>` and the name to the `export` line in `Makefile`, and `--build-arg "<TOOL>_VERSION=${<TOOL>_VERSION:-<default>}"` in the matching branch of `scripts/build.sh`.
6. If the upstream project publishes a signed RPM that already installs into `/usr` (Smallstep), verify the signature instead of repackaging (`common/scripts/fetch-smallstep-rpm.sh`).

### Pattern 3: containerized system service (Podman Quadlet)

Use for telemetry and runtime daemons that run well in a container and should not inject binaries into the host (Tetragon is the model).

1. Add `common/config/usr/share/containers/systemd/<name>.container` with `[Unit]`, `[Container]` (`Image=`, `ContainerName=`, volumes, `Exec=`) and `[Install] WantedBy=multi-user.target`. Use a placeholder such as `@TETRAGON_IMAGE@` for the image reference.
2. In `images/base/Containerfile` add `ARG <NAME>_IMAGE=<default>` and substitute and validate at build time:

   ```dockerfile
   RUN sed -i "s#@TETRAGON_IMAGE@#${TETRAGON_IMAGE}#" /usr/share/containers/systemd/tetragon.container \
       && out=$(/usr/libexec/podman/quadlet -dryrun -no-kmsg-log 2>&1) && echo "$out" | grep -q "^---tetragon.service---" \
       && ! echo "$out" | grep -qi "error"
   ```
3. Create host directories with a `common/config/usr/lib/tmpfiles.d/<name>.conf` file (never ship content in `/var`). Quadlet generates and enables the service at boot.
4. Pass the image through `Makefile` (`<NAME>_IMAGE ?=` and `export`) and `scripts/build.sh`, so organisations can point at an internal mirror. With `sigstoreSigned` enforcement add the repository to `/etc/containers/policy.json` ([signing-and-cicd.md](signing-and-cicd.md)).
5. Privileged containers need `SecurityLabelDisable=true` under SELinux; document why in the unit.

### Pattern 4: developer toolchains and scoped fapolicyd rules

- Edit `common/scripts/install-engineering.sh` (packages, repositories, config). Both `engineering` and `engineering-nvidia` run it, so a change applies to both. Add new repo files under `images/engineering/config/etc/yum.repos.d/` and import the key with a pinned fingerprint as the script does for Microsoft.
- Environment modules: ship modulefiles in `/usr/share/modulefiles/` (in an image) or `/etc/modulefiles/` (per host). Lmod is installed in `base`.
- fapolicyd: extend `images/engineering/config/etc/fapolicyd/rules.d/30-engineering.rules` with the narrowest rule that works (`exe=` of the interpreter or application, `dir=/var/home/`, an explicit `ftype=`); never disable the daemon or allow all of `/var/home`. Validate with `fagenrules && fagenrules --check` and `fapolicyd-cli --check-config` (`install-engineering.sh` runs the first pair; `scripts/lint.sh` runs both).
- Third-party plugins that download binaries at run time (krew, VS Code extensions with native helpers) are blocked by default; document the trust command (`fapolicyd-cli --file add ...`) rather than widening rules.

## 4. Adding devices, peripherals and drivers

### In-tree drivers and firmware

- Install firmware or vendor packages with Pattern 1 (for example a `linux-firmware` subpackage or a vendor RPM).
- Load modules with a file in `common/config/etc/modules-load.d/` (base) or the flavor's `config/etc/modules-load.d/`; blacklist conflicting drivers with `etc/modprobe.d/<name>.conf` (`blacklist <module>` and, if needed, `options <module> ...`). The NVIDIA files in `common/nvidia/config/etc/modprobe.d/` are the model.
- Kernel arguments: add `/usr/lib/bootc/kargs.d/<NN>-<name>.toml` with `kargs = ["...", "..."]`. For base, put the file in `common/kargs/` (installed by `install-config.sh /run/build-config /run/build-kargs` in `images/base/Containerfile`); for a flavor create a directory such as `common/<name>/kargs/` and pass it as the second argument of `install-config.sh`, as `images/desktop-nvidia/Containerfile` does with `common/nvidia/kargs/20-nvidia.toml`. Verify on a host with `cat /proc/cmdline` after reboot.

### Device node permissions

- Peripherals used by the logged-in user (smartcard readers, FIDO2 keys, USB instruments): prefer a udev rule with `TAG+="uaccess"` in `etc/udev/rules.d/<NN>-<name>.rules` so access follows the active seat, instead of adding users to groups.
- Devices used by daemons or administrators: define a system group in `usr/lib/sysusers.d/<name>.conf` and give the node `GROUP="<group>", MODE="0660"` in the udev rule. `aiadmin` reaches `/dev/tpmrm0` through the existing `tss` group.
- SELinux: confined users (`staff_t`, the domain of `%wheel` members) cannot use new device types by default. DAC permission is not enough. Ship a minimal CIL module and install it at build time with `semodule -i`, as `common/scripts/setup-admin-user.sh` does for `staff_tpm`:

  ```
  (allow staff_t <device_type_t> (chr_file (getattr open read write ioctl lock append)))
  ```
  Find the denied type with `ausearch -m avc` on a host or a test VM, and keep rules as narrow as the denial.
- USBGuard is installed but intentionally not enabled in the image (V-280963 exception): the policy depends on the hardware. Deploy a per-host policy (`usbguard generate-policy`) at provisioning, and make sure smartcard readers are in the allow-list.

### Out-of-tree kernel modules (GPU and similar)

`common/scripts/build-nvidia-kmod-rpm.sh`, `sync-kernel.sh`, `install-nvidia-driver.sh` and `images/desktop-nvidia/Containerfile` implement the full pattern; copy their structure.

1. Throwaway `kmod-builder` stage (`FROM ${BASE_IMAGE} AS kmod-builder`). Run `common/scripts/sync-kernel.sh` first: it keeps exactly one kernel in `/usr/lib/modules` and upgrades it when Rocky no longer publishes `kernel-devel` for the installed version (the upstream bootc base can lag a point release).
2. Install `kernel-devel-<kver>`, compilers and the DKMS or source package in that stage only. Build against `/usr/lib/modules/<kver>/build` for exactly that kernel. Optional Secure Boot signing uses the build secrets `mok_key` and `mok_cert` (`/run/secrets/mok_key`, `/run/secrets/mok_cert`) with `/usr/src/kernels/<kver>/scripts/sign-file sha256`.
3. Package the compiled `.ko` files as a binary RPM that installs under `/usr/lib/modules/<kver>/extra/<name>/`, requires `kernel-uname-r = <kver>`, and runs `depmod -a <kver>` in `%post`. Write the kernel version and package versions to an env file in `/out`.
4. Final stage: run `sync-kernel.sh "$KVER"` so the image has the identical kernel, install the prebuilt kmod RPM and the matching userspace RPMs, run `depmod -a "$KVER"`. No compiler, `dkms`, `kernel-devel` or `epel-release` may remain; exclude them explicitly if a dependency pulls them (`dnf --exclude=...`), as `install-nvidia-driver.sh` does.
5. Add early-boot kargs (`/usr/lib/bootc/kargs.d/20-<driver>.toml`), module blacklists, and rebuild the FIPS initramfs for the new modules and kargs with the same command the NVIDIA script uses: `dracut --no-hostonly --kver "$KVER" --reproducible -v --add ostree --add fips -f /usr/lib/modules/$KVER/initramfs.img` (add `--omit-drivers <module>` for conflicting drivers), then `chmod 0644` on the file.
6. Make the module flavor the parent of its derived flavors (`engineering-nvidia` builds `FROM desktop-nvidia` and only adds `install-engineering.sh`), so modules are compiled and stored once.
7. Add lint assertions (single kernel in `/usr/lib/modules`, `modinfo -k <kver> <module>`, no `dkms` or `kernel-devel`, kargs file present) as in the `desktop-nvidia|engineering-nvidia` block of `scripts/lint.sh`.

## 5. Adding an image flavor

Checklist (all touchpoints):

1. Choose the parent from the DAG. Build on the lowest node that has everything you need.
2. Create `images/<flavor>/Containerfile` with `ARG BASE_IMAGE=localhost/rocky10-bootc-<parent>:latest`, `FROM ${BASE_IMAGE}`, the `LABEL`s used by the other Containerfiles, your install and config steps (bind-mount `common/scripts` and your overlay, never `COPY`, so scripts stay out of layers), and finally `finalize-image.sh <flavor>` plus `bootc container lint --fatal-warnings`. Optional: `images/<flavor>/config/` overlay (installed with `install-config.sh`) and a kargs directory passed as the second argument.
3. `scripts/build.sh`: add the flavor to the usage lines and the `case` that maps flavor to parent, and any build args or secrets. `Makefile`: add it to `FLAVORS`, add a dependency target (`<flavor>: <parent> ##` running `scripts/build.sh <flavor>`), put it in the `all` prerequisites, and add `disk-<flavor>` if useful.
4. `scripts/lint.sh`: add the flavor to the `case $flavor` blocks that define role checks (target and display manager for GUI flavors, absence checks for headless ones) and add assertions for what the flavor contributes.
5. STIG: in `scripts/scan-stig.sh` map the flavor to an existing offline profile (`bootc-base`, `bootc-desktop` or `bootc-kiosk`). Add a profile pair in `common/stig/profiles/` (`bootc-<role>.yaml` and `bootc-host-<role>.yaml`) only for a genuinely distinct role, with matching scope in `common/stig/exceptions.yaml`, and run `apply-stig.sh bootc-host-<role>` in the Containerfile only if the role differs from the parent.
6. Disk and ISO: `scripts/build-disk.sh` has flavor-to-config case statements; add `disk-configs/iso-<flavor>.toml` (copy an existing one and adjust LV sizes and mount options) and map the flavor. `scripts/test-vm.sh` uses the ISO path `output/<flavor>-iso/bootiso/install.iso`.
7. Build and verify: `make <flavor>`, `make lint-<flavor>`, `make scan-<flavor>`. Seed baselines with `make update-baselines` (writes `common/stig/baselines/<flavor>-baseline.json` and `common/packages/baselines/<flavor>-packages-baseline.json`). Add the flavor to the loops in `ci/github-actions-build-sign.yml`, `ci/gitlab-ci.yml` and `ci/harness-pipeline.yaml`, and update `README.md`, `docs/architecture.md` and [user-guide.md](user-guide.md).

## 6. Updating STIG rules, profiles and exceptions

- Content: `stigctl` ships the `rhel10/v1r3` baseline (`/usr/share/stigctl/stig/rhel10/v1r3`). `common/stig/profiles/*.yaml` define profiles; `common/stig/exceptions.yaml` holds the approved exceptions. Both are copied into `/usr/share/stigctl/` in `base` (step "DISA STIG remediation with stigctl" of `images/base/Containerfile`), so booted hosts use the same policy.
- Profiles: `bootc-host-server`, `bootc-host-desktop` and `bootc-host-kiosk` describe booted hosts and are used for build-time remediation (`apply-stig.sh`); `bootc-base`, `bootc-desktop` and `bootc-kiosk` are offline image profiles used only by `scripts/scan-stig.sh`. `stigctl apply` skips rules with an approved exception, so build-time remediation must use the host profiles or kernel, sysctl, audit and service hardening would not be written into the image.
- Exception schema (`schema_version: 1`, key `exceptions:` then the V-ID):
  - `status`: `exception` (approved deviation) or `not_applicable` (the DISA check text allows it for the role or architecture).
  - `scope.profiles`: list of profile ids the entry applies to.
  - `justification`: `reason` (required), `impact`, `risk`.
  - `compensating_controls`: list (for `exception`).
  - `approval`: `ticket`, `owner`, `approved_by`, `approved_date`.
  - `lifecycle`: `created`, `expires`, `review_interval_days`.
- Prefer fixing a failing rule (install the package, set the config) over waiving it. Waive offline-only checks in the offline profiles, role differences in role scopes, and nothing else.
- Validate with `stigctl --content-root /usr/share/stigctl exceptions lint rhel10:v1r3 --strict` inside a built image, or point `--content-root` at a directory containing `stig/rhel10/v1r3/` with your `exceptions.yaml` and a `profiles/` folder. `scripts/lint.sh` runs the non-strict lint on every image.
- Keep [stig-exceptions.md](stig-exceptions.md) aligned with `exceptions.yaml`, and refresh the STIG baselines (`make update-baselines`) after review.
- Upgrading stigctl or the baseline: set `STIGCTL_VERSION` (`STIGCTL_BASELINE`, format `rhel10/v1r3`, is read by `common/scripts/build-stigctl-rpm.sh`; `apply-stig.sh` and `scan-stig.sh` use `STIGCTL_BASELINE` in the form `rhel10:v1r3`). Re-run `exceptions lint`, rebuild, scan all flavors and review new or resolved findings and the added or removed rules before updating baselines.

## 7. Testing, baselines and pull request checklist

Run before opening a pull request:

1. Syntax: `bash -n scripts/*.sh common/scripts/*.sh` and `python3 -m py_compile scripts/*.py`; `python3 -c 'import yaml; yaml.safe_load(open("ci/harness-pipeline.yaml"))'` for CI files you touched.
2. Build: `make <flavor>`, or `CI_BUILD=1 make all` for the CI path (no intermediate layers, squashed output).
3. Lint: `make lint` must report no failures.
4. Scan: `make scan` or `make scan-<flavor>`; read the failing V-IDs in `reports/<flavor>-summary.json`.
5. Compare: `make compare-changes`, then read `reports/stig-diff.md` and `reports/pkg-diff.md`. Every new finding and every added, removed or changed package must be intentional.
6. Baselines: `make update-baselines` only after step 5 is reviewed, then commit the changed `common/stig/baselines/*.json` and `common/packages/baselines/*.json` with the change that caused them.
7. Boot, driver, partition or desktop changes: build the installer (`make iso-<flavor>`), install it in a VM (`make vm-<flavor>`, options in [user-guide.md](user-guide.md)), check login, the graphical session, `systemctl --failed`, and run a live scan on the host: `sudo stigctl --content-root /usr/share/stigctl scan rhel10:v1r3 --profile bootc-host-<server|desktop|kiosk>`.
8. Docs: update `README.md`, [architecture.md](architecture.md), [base-tools.md](base-tools.md) or [stig-exceptions.md](stig-exceptions.md) when behavior, versions or exceptions change.
