#!/bin/bash
# Overlay a config tree onto / and normalise ownership and permissions.
# Usage: install-config.sh <overlay-dir> [kargs-dir]
set -euo pipefail

overlay=${1:?overlay directory required}
kargs=${2:-}

cp -a --no-preserve=ownership "$overlay"/. /
(cd "$overlay" && find . -type f -print0) | while IFS= read -r -d '' rel; do
    chown root:root "/${rel#./}"
done

[[ -f /etc/sudoers.d/10-admin-wheel ]] && chmod 0440 /etc/sudoers.d/10-admin-wheel
# Only touch files that came from the overlay; RPM-owned files in the same directories (for example the
# sshd_config.d files that the STIG remediation sets to 0600) keep their modes.
while IFS= read -r -d '' rel; do
    chmod 0644 "/${rel#./}"
done < <(cd "$overlay" && find . -type f \( -path './etc/ssh/sshd_config.d/*' -o -path './etc/fapolicyd/rules.d/*' \
    -o -path './etc/sysctl.d/*' -o -path './etc/krb5.conf.d/*' \) -print0)
while IFS= read -r -d '' rel; do
    chmod 0600 "/${rel#./}"
done < <(cd "$overlay" && find . -type f -path './etc/sssd/conf.d/*' -print0)
[[ -f /usr/libexec/fapolicyd-bootc-sync.sh ]] && chmod 0755 /usr/libexec/fapolicyd-bootc-sync.sh

if [[ -n "$kargs" ]]; then
    install -d -m 0755 /usr/lib/bootc/kargs.d
    install -m 0644 "$kargs"/*.toml /usr/lib/bootc/kargs.d/
fi
