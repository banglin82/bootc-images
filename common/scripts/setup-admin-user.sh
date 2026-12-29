#!/bin/bash
# Create the bootstrap 'aiadmin' account (wheel + tss for /dev/tpmrm0, no home in the image: it is
# created at first boot by tmpfiles.d) and lock root.
# Optional inputs (never stored in git):
#   /run/secrets/admin_ssh_key         public key(s) for aiadmin
#   /run/build-admin/authorized_keys   same, from common/admin (gitignored)
#   /run/secrets/admin_password_hash   crypt(3) hash, forces a change at first login;
#                                      the literal value 'lock' locks the account password
# Without a password secret, aiadmin gets the default bootstrap password documented in README.md
# (rotate it with `sudo passwd aiadmin` after first boot).
set -euo pipefail

SECRETS_DIR=${SECRETS_DIR:-/run/secrets}
ADMIN_DIR=${ADMIN_DIR:-/run/build-admin}
DEFAULT_BOOTSTRAP_PASSWORD='Pa$$word123456'

id aiadmin >/dev/null 2>&1 || useradd -M -G wheel,tss -s /bin/bash aiadmin
usermod -aG wheel,tss aiadmin

passwd -l root >/dev/null

# staff_t (the confined login domain of wheel users) may not use the TPM by default; allow aiadmin (group tss) to reach /dev/tpmrm0
selinux_module=$(mktemp -d)/staff_tpm.cil
cat > "$selinux_module" <<'CIL'
(allow staff_t tpm_device_t (chr_file (getattr open read write ioctl lock append)))
CIL
semodule -i "$selinux_module"
rm -rf "$(dirname "$selinux_module")"

semanage login -a -s staff_u %wheel 2>/dev/null || semanage login -m -s staff_u %wheel

keys=
if [[ -s "$SECRETS_DIR/admin_ssh_key" ]]; then
    keys="$SECRETS_DIR/admin_ssh_key"
elif [[ -s "$ADMIN_DIR/authorized_keys" ]]; then
    keys="$ADMIN_DIR/authorized_keys"
fi
if [[ -n "$keys" ]]; then
    install -d -m 0755 -o root -g root /etc/ssh/authorized_keys.d
    install -m 0600 -o aiadmin -g aiadmin "$keys" /etc/ssh/authorized_keys.d/aiadmin
    echo "aiadmin SSH key installed"
fi

if [[ -s "$SECRETS_DIR/admin_password_hash" ]]; then
    hash=$(tr -d '\n' < "$SECRETS_DIR/admin_password_hash")
    if [[ $hash == lock ]]; then
        passwd -l aiadmin >/dev/null
        echo "aiadmin password locked"
    else
        case "$hash" in
            '$6$'*|'$y$'*|'$5$'*) ;;
            *) echo "ERROR: admin_password_hash must be 'lock' or a SHA-256/512 or yescrypt crypt hash" >&2; exit 1 ;;
        esac
        usermod -p "$hash" aiadmin
        chage -m 1 -M 60 -W 7 -d 0 aiadmin
        echo "aiadmin password hash installed (change forced at first login)"
    fi
else
    hash=$(printf '%s' "$DEFAULT_BOOTSTRAP_PASSWORD" | openssl passwd -6 -stdin)
    usermod -p "$hash" aiadmin
    chage -m 1 -M 60 -W 7 aiadmin
    echo "aiadmin default bootstrap password installed (rotate after first boot)"
fi
