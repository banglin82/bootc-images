#!/bin/bash
# Strip build leftovers and make /var and /run clean for `bootc container lint`.
# Usage: finalize-image.sh <name>
# - removes package-manager state, logs and other regular files under /var
# - removes /run leftovers created by RPM payloads (build mounts are kept)
# - records accounts created by RPM scriptlets in a sysusers.d snippet
# - records every remaining /var directory in a tmpfiles.d snippet so it is
#   recreated on deployed systems (what rpm-ostree's autovar does)
set -euo pipefail

name=${1:?image name required}

rm -rf /var/cache/* /var/lib/dnf /var/lib/authselect/backups/* /var/tmp/* /tmp/*
find /var -xdev \( -type f -o -type s -o -type p \) -not -path '/var/roothome/buildinfo/*' -delete
rm -rf /var/home/aiadmin /var/spool/mail/aiadmin
find /run -mindepth 1 -maxdepth 1 ! -name .containerenv ! -name secrets ! -name 'build-*' -exec rm -rf {} +

rm -rf /boot/*
rm -rf /var/lib/selinux
if [[ -L /usr/local && "$(readlink /usr/local)" == "/var/usrlocal" ]]; then
    ln -sfn ../var/usrlocal /usr/local
fi

lint_output=$(bootc container lint --no-truncate --skip nonempty-run-tmp 2>&1 || true)

sysusers="/usr/lib/sysusers.d/rocky-bootc-${name}.conf"
{
    echo "# Generated at image build time for accounts created by RPM scriptlets."
    awk '/entry without corresponding systemd sysusers.d/ { kind = ($0 ~ /passwd/) ? "u" : "g"; next }
         /^[^ ]/ { kind = "" }
         kind != "" && /^  [^ ]+$/ { print kind, $1 }' <<<"$lint_output" \
    | while read -r kind account; do
        if [[ $kind == u ]]; then
            IFS=: read -r _ _ uid gid gecos home shell < <(getent passwd "$account")
            printf 'u %s %s "%s" %s %s\n' "$account" "$uid" "${gecos:-$account}" "$home" "$shell"
        else
            IFS=: read -r _ _ gid _ < <(getent group "$account")
            printf 'g %s %s\n' "$account" "$gid"
        fi
    done
} > "$sysusers"
chmod 0644 "$sysusers"

snippet="/usr/lib/tmpfiles.d/rocky-bootc-var-${name}.conf"
{
    echo "# Generated at image build time; recreates /var directories shipped by RPMs."
    sed -nE 's/^[[:space:]]+(d \/var\/.*)$/\1/p' <<<"$lint_output" \
        | grep -vE '^d /var/lib/(selinux|rpm)([[:space:]]|/)' || true
} > "$snippet"
chmod 0644 "$snippet"
