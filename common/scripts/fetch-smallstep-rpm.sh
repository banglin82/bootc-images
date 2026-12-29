#!/bin/bash
# Throwaway-stage helper: download a Smallstep RPM and verify its signature without touching the image's
# RPM database or relaxing the FIPS policy.
# Usage: fetch-smallstep-rpm.sh <step-agent|step-desktop>
# Env: SMALLSTEP_VERSION (default 0.73.1), SMALLSTEP_CHANNEL (default edge), OUT (default /out)
set -euo pipefail

pkg=${1:?usage: fetch-smallstep-rpm.sh <step-agent|step-desktop>}
case "$pkg" in step-agent|step-desktop) ;; *) echo "ERROR: unknown package $pkg" >&2; exit 2 ;; esac

ver=${SMALLSTEP_VERSION:-0.73.1}
channel=${SMALLSTEP_CHANNEL:-edge}
OUT=${OUT:-/out}
key_url=https://packages.smallstep.com/keys/smallstep-0x889B19391F774443.gpg
primary_fpr=78E82890D40D5D397D19399F889B19391F774443
subkey_fpr=C63EB245365FA07B710680491E43859CB855223C
rpm_url=https://packages.smallstep.com/${channel}/${pkg}/linux/${ver}/${pkg}-${ver}-1.x86_64.rpm

work=$(mktemp -d)
curl --fail --silent --show-error --location --proto '=https' -o "$work/key.gpg" "$key_url"
fprs=$(gpg --show-keys --with-colons "$work/key.gpg" | grep '^fpr:')
for fpr in "$primary_fpr" "$subkey_fpr"; do
    grep -q ":${fpr}:" <<<"$fprs" || { echo "ERROR: Smallstep key fingerprint $fpr not found" >&2; exit 1; }
done

curl --fail --silent --show-error --location --proto '=https' -o "$work/${pkg}.rpm" "$rpm_url"

# The Ed25519 primary key is rejected by the FIPS rpm policy, so verify in a throwaway database with the DEFAULT policy.
policy=/usr/share/crypto-policies/DEFAULT/rpm-sequoia.txt
mkdir -p "$work/rpmdb"
rpm --dbpath "$work/rpmdb" --initdb
env RPM_SEQUOIA_CRYPTO_POLICY=$policy rpm --dbpath "$work/rpmdb" --import "$work/key.gpg"
result=$(env RPM_SEQUOIA_CRYPTO_POLICY=$policy rpm --dbpath "$work/rpmdb" -K "$work/${pkg}.rpm")
echo "$result"
grep -q "digests signatures OK" <<<"$result" || { echo "ERROR: signature verification failed" >&2; exit 1; }

contents=$(rpm -qlp "$work/${pkg}.rpm")
if grep -qE '^/(var|usr/local)/' <<<"$contents"; then
    echo "ERROR: RPM ships files under /var or /usr/local" >&2
    exit 1
fi

mkdir -p "$OUT"
cp "$work/${pkg}.rpm" "$OUT/${pkg}.rpm"
printf '%s\n' "$contents" | sed -n 1,30p
