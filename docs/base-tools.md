# Tools by flavor

Upstream tarballs are verified (SHA-256 or GPG) in throwaway builder stages and repackaged as RPMs, so every binary is RPM-owned
(trusted by fapolicyd), lives in `/usr`, carries the native `bin_t` SELinux label and updates with `bootc upgrade`.
No RPM ships files in `/var` or `/usr/local`.

## In `base` (all flavors)

| Tool | Version variable (default) | Install location |
|---|---|---|
| Elastic Agent FIPS | `ELASTIC_AGENT_VERSION` (9.6.0), see [elastic-agent.md](elastic-agent.md) | `/usr/libexec/elastic-agent` |
| Tetragon | `TETRAGON_IMAGE` (`quay.io/cilium/tetragon:v1.8.0`) | Podman Quadlet `/usr/share/containers/systemd/tetragon.container`; host wrapper `/usr/bin/tetra` |
| kubectl | `KUBECTL_MINOR` (v1.38) | `/usr/bin/kubectl` (official Kubernetes RPM repo) |
| Smallstep Agent (`step-agent`) | `SMALLSTEP_VERSION` (0.73.1), `SMALLSTEP_CHANNEL` (edge) | upstream RPM: `/usr/bin/step-agent`, units, PKCS#11 module |
| stigctl | `STIGCTL_VERSION` (0.2.0), baseline `rhel10:v1r3` | `/usr/bin/stigctl`, `/usr/share/stigctl` (baseline, profiles, exceptions) |
| OpenBao | `OPENBAO_VERSION` (2.7.4) | `/usr/bin/bao` |
| OpenTofu | `OPENTOFU_VERSION` (1.13.12) | `/usr/bin/tofu` |
| Flux v2 CLI | `FLUX_VERSION` (2.10.2) | `/usr/bin/flux` (Flux v1 `fluxctl` is archived and not shipped) |
| krew | `KREW_VERSION` (0.5.0) | `/usr/bin/kubectl-krew` (`kubectl krew`) |
| kubelogin | `KUBELOGIN_VERSION` (1.36.5) | `/usr/bin/kubectl-oidc_login` (`kubectl oidc-login`), `/usr/bin/kubelogin` |
| talosctl | `TALOSCTL_VERSION` (1.14.8) | `/usr/bin/talosctl` |
| omnictl | `OMNICTL_VERSION` (1.15.1) | `/usr/bin/omnictl` |
| git, Podman + rootless stack, Lmod, tmux | distribution packages (Lmod via EPEL at build time) | |

## In `desktop` (inherited by `desktop-nvidia`, `engineering`, `engineering-nvidia`)

| Tool | Notes |
|---|---|
| Podman Desktop (`PODMAN_DESKTOP_VERSION`, 1.31.0) | `/usr/libexec/podman-desktop`, `/usr/bin/podman-desktop`, desktop entry |
| Smallstep Agent Desktop (`step-desktop`) | upstream RPM (`/usr/bin/step-desktop`, `smallstep.desktop`); `webkit2gtk4.1` comes from EPEL during that step |
| `jq`, `yq`, `gh` | `jq` from AppStream; `yq` and `gh` from EPEL (EPEL is installed only for that step and removed) |

`base` and `server` contain no Podman Desktop, Xwayland or cups; `kiosk` contains no Podman Desktop.

## Smallstep

The upstream `step-agent` and `step-desktop` RPMs already install into `/usr` (nothing in `/var` or `/usr/local`), so they are used as is.
`common/scripts/fetch-smallstep-rpm.sh` verifies the Smallstep signing key (primary `78E82890D40D5D397D19399F889B19391F774443`, RSA signing subkey
`C63EB245365FA07B710680491E43859CB855223C`) and each RPM's signature in a throwaway RPM database using the DEFAULT rpm-sequoia policy,
because the key's Ed25519 primary is rejected under FIPS; the image's FIPS policy and rpmdb are untouched. Override with
`SMALLSTEP_VERSION` and `SMALLSTEP_CHANNEL`. `step-agent.service` only starts once `/etc/step-agent/agent.yaml` exists (enrolment); the
PKCS#11 socket is enabled. The `step-agent` system account is a service account that the STIG account rules should list on booted hosts.

## Tetragon (Podman Quadlet)

Tetragon runs as a privileged container managed by Podman Quadlet: `/usr/share/containers/systemd/tetragon.container` generates
`tetragon.service` at boot (`WantedBy=multi-user.target`), validated at build time with `quadlet -dryrun`. The container uses
`SecurityLabelDisable=true` (eBPF/BTF/tracefs access under SELinux enforcing), host PID and cgroup namespaces, and mounts
`/etc/tetragon`, `/var/log/tetragon`, `/run/tetragon`, `/sys/fs/bpf` and the kernel BTF. `AutoUpdate=registry` lets `podman auto-update` pull new tags
when you reference a moving tag; pinned tags only change by rebuilding.

- Override the image for an internal signed mirror: `make base TETRAGON_IMAGE=registry.example.com/cilium/tetragon:v1.8.0`. If
  `/etc/containers/policy.json` enforces `sigstoreSigned` (see `signing-and-cicd.md`), add a policy entry for that registry/repository.
- TracingPolicies go in `/etc/tetragon/tetragon.tp.d/`; options in `/etc/tetragon/tetragon.conf.d/`.
- Host `sudo tetra getevents -o compact` works through the `/usr/bin/tetra` wrapper (`podman exec -i tetragon tetra`), which is RPM-owned and fapolicyd-trusted.
- Logs: `/var/log/tetragon`. The first start pulls the image, so the host needs registry access (or pre-pull it into the image store).

## Rootless Podman

`podman`, `skopeo`, `buildah`, `passt` (pasta networking), `netavark`/`aardvark-dns`, `crun` and `conmon` are installed.
`/etc/sysctl.d/99-rootless-podman.conf` enables user namespaces and rootless ping; `/etc/containers/containers.conf.d/10-rootless.conf`
selects netavark with pasta. `podman.socket` is enabled for all users (`systemctl --global`), giving each login a
`$XDG_RUNTIME_DIR/podman/podman.sock`. Local users such as `aiadmin` get `/etc/subuid` and `/etc/subgid` ranges from `useradd`; for
SSSD/domain users configure subid ranges centrally (IdM subid support) or add entries per host.

## Podman Desktop

`chrome-sandbox` is not SUID; the Chromium sandbox uses user namespaces. The SHA-256 of 1.31.0 is pinned in
`build-podman-desktop-rpm.sh`; for other versions the GitHub release digest is used, or set `PODMAN_DESKTOP_SHA256`.

## Kubernetes tooling

`kubectl` comes from `pkgs.k8s.io` with its GPG key pinned to fingerprint `DE15B14486CD377B9E876E1A234654DA9A296436` and `gpgcheck=1`;
bash completion is generated at build time. `kubectl krew install <plugin>` downloads plugins into the user's home directory
(`~/.krew`); because executables there are not RPM-owned, fapolicyd's default-deny blocks them unless you add explicit trust or a
scoped rule (see `docs/stig-exceptions.md`, engineering section, for the pattern). `kubectl oidc-login` / `kubelogin` handle OIDC login.

## Lmod

`module` is available in login shells. Site modulefiles go in `/etc/modulefiles` (administrator-managed) or `/usr/share/modulefiles`
(shipped in an image); extend `MODULEPATH` from `/etc/profile.d/`. `epel-release` is removed again after install.

## tmux

`tmux` is installed but is not any user's shell and is not started from `/etc/bashrc` or `/etc/profile.d/`.
