# NVIDIA flavors

`desktop-nvidia` (from `desktop`) adds the NVIDIA driver stack; `engineering-nvidia` builds on `desktop-nvidia` and adds the engineering toolchain, so the driver is compiled and stored only once.
The final images contain **no** `dkms`, `kernel-devel` or `epel-release`; modules are compiled in a throwaway
build stage and shipped as a plain RPM (`kmod-nvidia-prebuilt`).

```bash
make desktop-nvidia
make desktop-nvidia NVIDIA_FLAVOR=proprietary   # engineering-nvidia inherits the driver from it
make desktop-nvidia MOK_KEY_FILE=~/mok/MOK.priv MOK_CERT_FILE=~/mok/MOK.der
```

## Driver flavor and GPU support

| `NVIDIA_FLAVOR` | DKMS package | GPUs |
|---|---|---|
| `open` (default) | `kmod-nvidia-open-dkms` | Turing / RTX 2000 and newer, Ada, Blackwell, data-centre GPUs |
| `proprietary` | `kmod-nvidia-latest-dkms` | older Pascal / Maxwell (and newer) GPUs |

`NVIDIA_VERSION` (optional) pins the DKMS package version; the userspace RPMs are pinned to the exact
`epoch:version-release` of the module package that was built.

## How the build works

1. **kmod-builder stage**: `common/scripts/sync-kernel.sh` checks that `kernel-devel` for the installed kernel is
   still published. The upstream `rocky-bootc:10` image can lag a Rocky point release, in which case the kernel
   packages are upgraded in place so exactly one kernel stays in `/usr/lib/modules/`. The NVIDIA repository is added with a
   fingerprint-pinned key (`327FC5D76A76DC2099AEF71F7ABC4241CDF6BA43`, `gpgcheck=1`), EPEL 10 and CRB provide DKMS, and
   `build-nvidia-kmod-rpm.sh` builds the modules for that kernel and repackages them (`Provides: nvidia-kmod = <epoch>:<version>`).
2. **Final stage**: the same kernel version is enforced, the prebuilt RPM (`epel-release` is installed only for the `egl-gbm`, `egl-wayland2` and `egl-x11` dependencies and removed again; local-package GPG check disabled for that single
   transaction only; `/etc/dnf/dnf.conf` is untouched) and the matching userspace RPMs are installed, nouveau is blacklisted
   (`/usr/lib/bootc/kargs.d/20-nvidia.toml`, `/etc/modprobe.d/`), `nvidia-persistenced` is enabled and the FIPS initramfs is rebuilt
   with `--omit-drivers nouveau`.

Because the kernel may be newer than the one in `base`, the `-nvidia` images can ship a newer kernel than the other flavors.

## Secure Boot

Unsigned third-party modules are rejected when Secure Boot is enabled. Supply a Machine Owner Key at build time
(`MOK_KEY_FILE` = private key, `MOK_CERT_FILE` = certificate in PEM/DER as accepted by `sign-file`); the modules are signed with
`sign-file sha256` inside the build stage and the key is passed as a build secret (never stored in a layer). On each machine
enrol the public certificate once: `sudo mokutil --import MOK.der`, reboot and confirm in the MOK manager.
Without a key the modules are unsigned and require Secure Boot to be disabled.

## nvidia-container-toolkit

Not included: NVIDIA's `nvidia-container-toolkit.repo` sets `gpgcheck=0`, which violates the STIG rule
`enable_gpgcheck_for_all_repositories`. Add the toolkit only from a signed or internally mirrored repository that keeps
`gpgcheck=1` (drop its `.repo` and key into `common/repos/` and `common/gpg-keys/`).

## STIG notes

The NVIDIA flavors inherit the STIG remediation of their parent (`desktop`) and are scanned with the `bootc-desktop` stigctl profile; they are not remediated again at build time.
