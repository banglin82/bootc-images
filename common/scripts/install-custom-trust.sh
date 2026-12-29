#!/bin/bash
# Install organisation CA certificates, RPM GPG keys and dnf repositories that
# were dropped into common/certs, common/gpg-keys and common/repos.
# Sources are bind-mounted read-only under /run/build-scripts/../ by the
# Containerfile; override with CERTS_DIR / GPG_DIR / REPOS_DIR.
set -euo pipefail

CERTS_DIR=${CERTS_DIR:-/run/build-certs}
GPG_DIR=${GPG_DIR:-/run/build-gpg-keys}
REPOS_DIR=${REPOS_DIR:-/run/build-repos}

shopt -s nullglob

anchors=0
for f in "$CERTS_DIR"/*.crt "$CERTS_DIR"/*.pem; do
    base=$(basename "$f")
    [[ $base == .* || $base == README* ]] && continue
    openssl x509 -in "$f" -noout >/dev/null 2>&1 \
        || { echo "ERROR: $base is not a valid PEM certificate" >&2; exit 1; }
    install -m 0644 "$f" "/etc/pki/ca-trust/source/anchors/${base%.*}.crt"
    anchors=$((anchors + 1))
done
if (( anchors > 0 )); then
    update-ca-trust extract
fi
echo "custom CA certificates installed: $anchors"

keys=0
for f in "$GPG_DIR"/*.asc "$GPG_DIR"/*.gpg "$GPG_DIR"/*.key; do
    base=$(basename "$f")
    [[ $base == .* || $base == README* ]] && continue
    install -m 0644 "$f" "/etc/pki/rpm-gpg/$base"
    rpm --import "/etc/pki/rpm-gpg/$base"
    keys=$((keys + 1))
done
echo "custom RPM GPG keys imported: $keys"

repos=0
for f in "$REPOS_DIR"/*.repo; do
    base=$(basename "$f")
    [[ $base == .* ]] && continue
    if grep -qiE '^[[:space:]]*(repo_)?gpgcheck[[:space:]]*=[[:space:]]*(0|false|no)' "$f"; then
        echo "ERROR: $base disables gpgcheck; refusing to install" >&2
        exit 1
    fi
    if ! grep -qiE '^[[:space:]]*gpgcheck[[:space:]]*=[[:space:]]*(1|true|yes)' "$f"; then
        echo "ERROR: $base must set gpgcheck=1" >&2
        exit 1
    fi
    install -m 0644 "$f" "/etc/yum.repos.d/$base"
    repos=$((repos + 1))
done
echo "custom repositories installed: $repos"
