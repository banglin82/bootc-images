#!/bin/bash
# Select the FIPS crypto policy and make sure the initramfs carries the dracut
# fips module. Idempotent: the initramfs is only regenerated when needed.
set -euo pipefail

update-crypto-policies --no-reload --set FIPS

for modules_dir in /usr/lib/modules/*/; do
    kver=$(basename "$modules_dir")
    initramfs="/usr/lib/modules/$kver/initramfs.img"
    [[ -f "$modules_dir/vmlinuz" ]] || continue

    listing=$(lsinitrd "$initramfs" 2>/dev/null || true)
    if grep -qE '(^|/)fips\.sh$' <<<"$listing"; then
        echo "initramfs for $kver already contains the fips module"
        continue
    fi

    echo "regenerating initramfs for $kver with the fips module"
    dracut --no-hostonly --kver "$kver" --reproducible -v \
        --add ostree --add fips -f "$initramfs"
    chmod 0644 "$initramfs"
done
