#!/bin/bash
# Shared engineering layer (VS Code, Python 3.12, toolchain, scoped fapolicyd rules); used by the engineering and
# engineering-nvidia Containerfiles. The parent image has already been STIG-remediated.
# Env overrides: REPOS_DIR (/run/build-repos), SCRIPTS (/run/build-scripts), CONFIG_DIR (/run/build-config)
set -euo pipefail

REPOS_DIR=${REPOS_DIR:-/run/build-repos}
SCRIPTS=${SCRIPTS:-/run/build-scripts}
CONFIG_DIR=${CONFIG_DIR:-/run/build-config}
key=/etc/pki/rpm-gpg/RPM-GPG-KEY-microsoft

curl --fail --silent --show-error --location --proto '=https' --retry 3 --retry-all-errors --connect-timeout 30 \
    -o "$key" https://packages.microsoft.com/keys/microsoft.asc
gpg --show-keys --with-colons "$key" | grep -q '^fpr:::::::::BC528686B50D79E339D3721CEB3E94ADBE1229CF:' \
    || { echo "ERROR: Microsoft GPG key fingerprint mismatch" >&2; rm -f "$key"; exit 1; }
chmod 0644 "$key"
rpm --import "$key"
install -m 0644 "$REPOS_DIR/vscode.repo" /etc/yum.repos.d/vscode.repo

dnf -y install code python3 python3-pip python3-devel gcc gcc-c++ make cmake \
    jq vim-enhanced bash-completion openssh-clients
dnf clean all
rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log /var/lib/dnf/history*

"$SCRIPTS/install-config.sh" "$CONFIG_DIR"
fagenrules
fagenrules --check
