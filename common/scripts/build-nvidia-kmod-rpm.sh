#!/bin/bash
# Stage 1 helper: build NVIDIA kernel modules with DKMS for the (single) installed kernel and
# repackage them as a plain binary RPM so the final image needs no compiler, kernel-devel or dkms.
# Env: NVIDIA_FLAVOR=open|proprietary, NVIDIA_VERSION (optional pin), OUT (default /out)
# Optional secrets: /run/secrets/mok_key + /run/secrets/mok_cert sign the modules for Secure Boot.
set -euo pipefail

OUT=${OUT:-/out}
flavor=${NVIDIA_FLAVOR:-open}
version=${NVIDIA_VERSION:-}

case "$flavor" in
    open)        dkms_pkg=kmod-nvidia-open-dkms ;;
    proprietary) dkms_pkg=kmod-nvidia-latest-dkms ;;
    *) echo "ERROR: NVIDIA_FLAVOR must be open or proprietary" >&2; exit 2 ;;
esac
[[ -n $version ]] && dkms_pkg="${dkms_pkg}-${version}"

dirs=(/usr/lib/modules/*/)
[[ ${#dirs[@]} -eq 1 ]] || { echo "ERROR: expected exactly one kernel" >&2; exit 1; }
kver=$(basename "${dirs[0]}")

dnf -y install epel-release
dnf -y install --enablerepo=crb \
    "kernel-devel-${kver%.*}" kernel-headers dkms gcc gcc-c++ make elfutils-libelf-devel \
    rpm-build openssl xz "$dkms_pkg"

dkms_rpm=$(rpm -q --qf '%{NAME}\n' "${dkms_pkg%%-[0-9]*}")
read -r nv_epoch nv_ver nv_rel < <(rpm -q --qf '%{EPOCH} %{VERSION} %{RELEASE}\n' "$dkms_rpm")
[[ $nv_epoch == "(none)" ]] && nv_epoch=0
nv_evr="${nv_epoch}:${nv_ver}-${nv_rel}"

dkms_mod=$(dkms status | sed -nE "s#^([^/]+)/${nv_ver}[,:].*#\1#p" | head -1)
[[ -n $dkms_mod ]] || { echo "ERROR: no DKMS module for NVIDIA $nv_ver" >&2; exit 1; }
if ! dkms status -m "$dkms_mod" -v "$nv_ver" -k "$kver" | grep -q installed; then
    dkms build -m "$dkms_mod" -v "$nv_ver" -k "$kver"
    dkms install -m "$dkms_mod" -v "$nv_ver" -k "$kver"
fi

mod_root=/usr/lib/modules/$kver
mapfile -t modules < <(find "$mod_root/extra" "$mod_root/updates/dkms" -type f -name 'nvidia*.ko*' 2>/dev/null | sort)
for required in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do
    printf '%s\n' "${modules[@]}" | grep -qE "/${required}\.ko(\.[a-z]+)?$" \
        || { echo "ERROR: ${required}.ko not built for $kver" >&2; exit 1; }
done

stage=$(mktemp -d)
for ko in "${modules[@]}"; do
    install -m 0644 "$ko" "$stage/"
done

if [[ -s /run/secrets/mok_key && -s /run/secrets/mok_cert ]]; then
    sign_file=/usr/src/kernels/$kver/scripts/sign-file
    for f in "$stage"/*; do
        case "$f" in
            *.xz) xz -d "$f"; ko=${f%.xz}; compress=xz ;;
            *.zst) zstd -d --rm -q "$f"; ko=${f%.zst}; compress=zstd ;;
            *) ko=$f; compress= ;;
        esac
        "$sign_file" sha256 /run/secrets/mok_key /run/secrets/mok_cert "$ko"
        case "$compress" in
            xz) xz --check=crc32 "$ko" ;;
            zstd) zstd -q --rm "$ko" ;;
        esac
    done
    echo "modules signed with the supplied MOK key"
else
    echo "no MOK key supplied; modules are unsigned (Secure Boot must be disabled or modules signed later)"
fi

top=$(mktemp -d)
cat > "$top/kmod-nvidia-prebuilt.spec" <<SPEC
%global debug_package %{nil}
%global __os_install_post %{nil}
AutoReqProv: no
Name: kmod-nvidia-prebuilt
Epoch: ${nv_epoch}
Version: ${nv_ver}
Release: 1.${flavor}
Summary: Prebuilt NVIDIA ${flavor} kernel modules for ${kver}
License: Proprietary and GPL
BuildArch: x86_64
Provides: nvidia-kmod = ${nv_epoch}:${nv_ver}
Requires: kernel-uname-r = ${kver}

%description
NVIDIA kernel modules built with DKMS for kernel ${kver}.

%install
install -d %{buildroot}/usr/lib/modules/${kver}/extra/nvidia
install -m 0644 ${stage}/* %{buildroot}/usr/lib/modules/${kver}/extra/nvidia/

%post
/usr/sbin/depmod -a ${kver} || :

%files
%defattr(-,root,root,-)
/usr/lib/modules/${kver}/extra/nvidia
SPEC
rpmbuild -bb --define "_topdir $top" --define "_rpmdir $top/rpms" "$top/kmod-nvidia-prebuilt.spec"

mkdir -p "$OUT"
cp "$top"/rpms/x86_64/kmod-nvidia-prebuilt-*.rpm "$OUT/kmod-nvidia-prebuilt.rpm"
cat > "$OUT/nvidia-build.env" <<ENV
KVER=${kver}
NV_EVR=${nv_evr}
NV_FLAVOR=${flavor}
ENV
cat "$OUT/nvidia-build.env"
rpm -qlp "$OUT/kmod-nvidia-prebuilt.rpm"
