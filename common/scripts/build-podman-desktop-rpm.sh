#!/bin/bash
# Throwaway-stage helper: verify the Podman Desktop Linux tarball and repackage it as a bootc-native RPM
# installed under /usr/libexec/podman-desktop.
# Env: PODMAN_DESKTOP_VERSION (default 1.31.0), PODMAN_DESKTOP_SHA256 (optional override), OUT (default /out)
set -euo pipefail

ver=${PODMAN_DESKTOP_VERSION:-1.31.0}
OUT=${OUT:-/out}
tarball=podman-desktop-${ver}-x64.tar.gz
url=https://github.com/podman-desktop/podman-desktop/releases/download/v${ver}/${tarball}
pinned_sha256_1_31_0=9805871c4a5e4124b1bc0a7a7e411c2814214751a9dc7054d908add9ed405aa8

work=$(mktemp -d)
curl --retry 5 --retry-all-errors --connect-timeout 30 --max-time 900 --fail --silent --show-error --location --proto '=https' -o "$work/$tarball" "$url"

expected=${PODMAN_DESKTOP_SHA256:-}
if [[ -z $expected && $ver == 1.31.0 ]]; then
    expected=$pinned_sha256_1_31_0
fi
if [[ -z $expected ]]; then
    expected=$(curl --fail --silent --show-error \
        "https://api.github.com/repos/podman-desktop/podman-desktop/releases/tags/v${ver}" \
        | python3 -c "
import json, sys
name = sys.argv[1]
for asset in json.load(sys.stdin)['assets']:
    if asset['name'] == name and asset.get('digest', '').startswith('sha256:'):
        print(asset['digest'][7:])
" "$tarball")
fi
[[ -n $expected ]] || { echo "ERROR: no SHA-256 known for $tarball; set PODMAN_DESKTOP_SHA256" >&2; exit 1; }
echo "${expected}  ${work}/${tarball}" | sha256sum -c -

tar -xzf "$work/$tarball" -C "$work"
top_dir=$work/podman-desktop-${ver}-x64
[[ -x $top_dir/podman-desktop ]] || { echo "ERROR: unexpected tarball layout" >&2; exit 1; }

stage=$work/stage
install -d "$stage/usr/libexec" "$stage/usr/bin" "$stage/usr/share/applications"
cp -a "$top_dir" "$stage/usr/libexec/podman-desktop"
chmod 0755 "$stage/usr/libexec/podman-desktop/chrome-sandbox"
ln -s /usr/libexec/podman-desktop/podman-desktop "$stage/usr/bin/podman-desktop"

icon=
if icon_path=$(find "$stage/usr/libexec/podman-desktop/resources" -maxdepth 2 \( -name '*.png' -o -name '*.svg' \) 2>/dev/null | head -1) && [[ -n $icon_path ]]; then
    icon=${icon_path#"$stage"}
fi
cat > "$stage/usr/share/applications/podman-desktop.desktop" <<DESKTOP
[Desktop Entry]
Name=Podman Desktop
Comment=Manage containers, pods and Kubernetes
Exec=/usr/bin/podman-desktop %U
Terminal=false
Type=Application
Categories=Development;System;
${icon:+Icon=$icon}
DESKTOP
chmod 0644 "$stage/usr/share/applications/podman-desktop.desktop"

top=$work/rpmbuild
mkdir -p "$top"
cat > "$top/podman-desktop.spec" <<SPEC
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
AutoReqProv: no
Name: podman-desktop
Version: ${ver}
Release: 1.bootc
Summary: Podman Desktop packaged for bootc
License: Apache-2.0
BuildArch: x86_64

%description
Podman Desktop (Electron) installed under /usr/libexec/podman-desktop. chrome-sandbox is not SUID;
the sandbox relies on unprivileged user namespaces.

%install
cp -a ${stage}/. %{buildroot}/

%files
%defattr(-,root,root,-)
/usr/libexec/podman-desktop
/usr/bin/podman-desktop
/usr/share/applications/podman-desktop.desktop
SPEC
rpmbuild -bb --define "_topdir $top" --define "_rpmdir $top/rpms" "$top/podman-desktop.spec"
mkdir -p "$OUT"
cp "$top"/rpms/x86_64/podman-desktop-*.rpm "$OUT/podman-desktop.rpm"
contents=$(rpm -qlp "$OUT/podman-desktop.rpm")
if grep -qE '^/(var|usr/local)/' <<<"$contents"; then
    echo "ERROR: RPM must not ship files under /var or /usr/local" >&2
    exit 1
fi
printf '%s\n' "$contents" | sed -n 1,10p
