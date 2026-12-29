# Elastic Agent (FIPS)

Every flavor inherits `elastic-agent-fips` (default `ELASTIC_AGENT_VERSION=9.6.0`, the FIPS 140-3 distribution, CMVP #5247) from `base`.

## Why a custom RPM

Elastic publishes a FIPS tarball but no FIPS RPM, and the stock RPM keeps all executables under `/var/lib/elastic-agent/data/`,
which a bootc image cannot ship (`/var` must be empty and is never updated by `bootc upgrade`). A throwaway `pkg-builder` stage
(`common/scripts/build-elastic-agent-rpm.sh`) therefore:

1. verifies the Elastic signing key fingerprint (`46095ACC8548582C1A2699A9D27D666CD88E42B4`),
2. downloads the tarball and checks both its SHA-512 and its detached GPG signature,
3. builds `elastic-agent-fips.rpm` that installs the immutable tree into `/usr/libexec/elastic-agent/`, a wrapper `/usr/bin/elastic-agent`,
   configuration under `/etc/elastic-agent/`, a systemd unit and a `tmpfiles.d` file. The RPM contains no files under `/var`.

Download/extraction/build artifacts stay in the throwaway builder stage. Because every binary is RPM-owned, `fapolicyd` trusts it without exceptions, SELinux labels it
`bin_t` natively, and it updates atomically with the image. At boot `tmpfiles.d` creates `/var/lib/elastic-agent` and symlinks the
data directory entries back to `/usr/libexec`.

## Fleet enrolment after boot

`elastic-agent.service` is enabled but only starts once `/etc/elastic-agent/fleet.yml` exists:

```bash
sudo elastic-agent enroll --url=https://fleet.yourorg.example:8220 --enrollment-token=<TOKEN>
# private CA not already in common/certs/: add --certificate-authorities=/path/ca.pem
sudo systemctl start elastic-agent
```

## Upgrades

Disable Fleet-managed agent upgrades in the Fleet policy on bootc hosts. Upgrade by bumping `ELASTIC_AGENT_VERSION`
(`make base ELASTIC_AGENT_VERSION=9.6.1`), rebuilding the flavors and rolling out with `bootc upgrade`.

## Elastic Defend & fapolicyd

Elastic Agent stays host-installed (rather than running as a Podman Quadlet) because **Elastic Defend (Endpoint Security)** is not
supported in containerized Elastic Agents. On Rocky Linux 10 BootC, `/opt` symlinks to writable `/var/opt` (and the ISO Kickstarts
mount `/var` without `noexec`), so Elastic Defend can install into `/opt/Elastic/Endpoint/`.

Components bundled in `/usr/libexec/elastic-agent/` are trusted automatically by `fapolicyd`. When a Fleet policy deploys Elastic
Defend or additional downloaded integrations under `/opt/Elastic/Endpoint/` or `/var/lib/elastic-agent/`, `fapolicyd`'s default-deny
will block executing those non-RPM binaries until you add them to the trust database (`fapolicyd-cli --file add /opt/Elastic/Endpoint
--trust-file elastic-defend && fapolicyd-cli --update`) or add a narrowly scoped rule in `/etc/fapolicyd/rules.d/`.
