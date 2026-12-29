#!/bin/bash
# Stage 2 helper (EPEL is only used for the egl-* userspace dependencies and is removed again): install the prebuilt kmod RPM and the matching NVIDIA userspace, then rebuild the FIPS initramfs.
# Expects /run/nvidia-out/{kmod-nvidia-prebuilt.rpm,nvidia-build.env} from the kmod-builder stage.
set -euo pipefail

SCRIPTS=${SCRIPTS:-/run/build-scripts}
OUT=${OUT:-/run/nvidia-out}
# shellcheck disable=SC1091
. "$OUT/nvidia-build.env"

"$SCRIPTS/sync-kernel.sh" "$KVER"
"$SCRIPTS/install-nvidia-repo.sh"

available=$(dnf -q repoquery --available --qf '%{name} %{epoch}:%{version}-%{release}\n' \
    'nvidia-*' 'libnvidia-*' 2>/dev/null || true)
pkgs=()
for p in nvidia-driver nvidia-driver-libs nvidia-driver-cuda nvidia-driver-cuda-libs nvidia-kmod-common \
         nvidia-persistenced nvidia-settings libnvidia-fbc libnvidia-ml; do
    if grep -qx "$p $NV_EVR" <<<"$available"; then
        pkgs+=("$p-$NV_EVR")
    else
        echo "note: $p has no $NV_EVR build; using the newest compatible version"
        pkgs+=("$p")
    fi
done

dnf -y install epel-release
dnf -y install --setopt=localpkg_gpgcheck=0 \
    --exclude=dkms --exclude=kmod-nvidia-open-dkms --exclude=kmod-nvidia-latest-dkms --exclude=nvidia-open \
    "$OUT/kmod-nvidia-prebuilt.rpm" nvidia-driver-selinux "${pkgs[@]}"
dnf -y remove epel-release
dnf clean all
rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log /var/lib/dnf/history*

depmod -a "$KVER"

for unit in nvidia-persistenced nvidia-suspend nvidia-hibernate nvidia-resume; do
    if [[ -f /usr/lib/systemd/system/$unit.service ]]; then
        systemctl enable "$unit.service"
    fi
done

dracut --no-hostonly --kver "$KVER" --reproducible -v --add ostree --add fips \
    --omit-drivers nouveau -f "/usr/lib/modules/$KVER/initramfs.img"
chmod 0644 "/usr/lib/modules/$KVER/initramfs.img"
