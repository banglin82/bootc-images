#!/bin/bash
# Apply the RHEL 10 STIG baseline with stigctl.
# Usage: apply-stig.sh <profile>
# Profiles live in /usr/share/stigctl/profiles (installed from common/stig/profiles). Build-time remediation uses the
# booted-host profiles (bootc-host-*): the image is the future host, so kernel, sysctl, audit and service settings
# must be written into it. The offline image profiles (bootc-base/desktop/kiosk) only relax what a container scan
# cannot verify and are used by scripts/scan-stig.sh.
set -euo pipefail

profile=${1:?usage: apply-stig.sh <profile>}
baseline=${STIGCTL_BASELINE:-rhel10:v1r3}
root=${STIGCTL_ROOT:-/usr/share/stigctl}

stigctl --content-root "$root" exceptions lint "$baseline"
stigctl --content-root "$root" apply "$baseline" --profile "$profile" --yes

dnf clean all
rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log /var/lib/dnf/history* /var/tmp/* /tmp/*
