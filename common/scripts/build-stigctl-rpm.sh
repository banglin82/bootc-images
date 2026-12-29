#!/bin/bash
# Throwaway-stage helper: download, checksum-verify and package stigctl (RHEL 10 STIG remediation/validation CLI)
# as a bootc-native RPM. The repo-tracked profiles and exceptions are installed separately from common/stig/, so the
# upstream exceptions.yaml and profiles/ are intentionally not packaged.
# Env: STIGCTL_VERSION (0.2.0), STIGCTL_BASELINE (rhel10/v1r3), OUT (/out)
set -euo pipefail

STIGCTL_VERSION=${STIGCTL_VERSION:-0.2.0}
STIGCTL_BASELINE=${STIGCTL_BASELINE:-rhel10/v1r3}
OUT=${OUT:-/out}
name=stigctl_${STIGCTL_VERSION}_linux_amd64
url=https://github.com/banglin82/stigctl/releases/download/v${STIGCTL_VERSION}

work=$(mktemp -d)
fetch() { curl --retry 3 --retry-all-errors --connect-timeout 30 --max-time 600 --fail --silent --show-error --location --proto '=https' -o "$2" "$1"; }
fetch "$url/$name.tar.gz" "$work/$name.tar.gz"
fetch "$url/checksums.txt" "$work/checksums.txt"

expected=$(awk -v n="$name.tar.gz" '$2 == n || $2 == "*" n { print $1; exit }' "$work/checksums.txt")
[[ -n $expected ]] || { echo "ERROR: no checksum for $name.tar.gz" >&2; exit 1; }
case ${#expected} in
    64)  actual=$(sha256sum "$work/$name.tar.gz" | awk '{print $1}') ;;
    128) actual=$(sha512sum "$work/$name.tar.gz" | awk '{print $1}') ;;
    *)   echo "ERROR: unsupported checksum length ${#expected}" >&2; exit 1 ;;
esac
[[ $actual == "$expected" ]] || { echo "ERROR: checksum mismatch for $name.tar.gz" >&2; exit 1; }
echo "verified $name.tar.gz"

tar -xzf "$work/$name.tar.gz" -C "$work"
src=$(find "$work" -mindepth 1 -maxdepth 2 -type f -name stigctl -perm -u+x | head -1)
[[ -n $src ]] || { echo "ERROR: stigctl binary not found in tarball" >&2; exit 1; }
src=$(dirname "$src")
baseline_dir=stig/${STIGCTL_BASELINE}
[[ -d $src/$baseline_dir ]] || { echo "ERROR: $baseline_dir not found in tarball" >&2; exit 1; }

stage=$work/stage
install -d "$stage/usr/bin" "$stage/usr/share/bash-completion/completions" "$stage/usr/share/stigctl/$(dirname "$baseline_dir")"
install -m 0755 "$src/stigctl" "$stage/usr/bin/stigctl"
"$src/stigctl" completion bash > "$stage/usr/share/bash-completion/completions/stigctl" 2>/dev/null \
    || rm -f "$stage/usr/share/bash-completion/completions/stigctl"
cp -a "$src/$baseline_dir" "$stage/usr/share/stigctl/$baseline_dir"
rm -f "$stage/usr/share/stigctl/$baseline_dir/exceptions.yaml"
install -m 0644 "$src/LICENSE" "$stage/usr/share/stigctl/LICENSE"
install -m 0644 "$src/README.md" "$stage/usr/share/stigctl/README.md"
find "$stage/usr/share/stigctl" -type d -exec chmod 0755 {} +
find "$stage/usr/share/stigctl" -type f -exec chmod 0644 {} +
chmod 0644 "$stage"/usr/share/bash-completion/completions/* 2>/dev/null || true

top=$work/rpmbuild
mkdir -p "$top"
cat > "$top/stigctl.spec" <<SPEC
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
AutoReqProv: no
Name: stigctl
Version: ${STIGCTL_VERSION}
Release: 1.bootc
Summary: Enterprise Linux STIG remediation and validation CLI (bootc packaging)
License: See /usr/share/stigctl/LICENSE
BuildArch: x86_64

%description
stigctl ${STIGCTL_VERSION} with the ${STIGCTL_BASELINE} baseline content in /usr/share/stigctl.
Profiles and exceptions are installed from the image repository, not by this package.

%install
cp -a ${stage}/. %{buildroot}/

%files
%defattr(-,root,root,-)
%attr(0755,root,root) /usr/bin/stigctl
/usr/share/stigctl
/usr/share/bash-completion/completions/*
SPEC
rpmbuild -bb --define "_topdir $top" --define "_rpmdir $top/rpms" "$top/stigctl.spec" >/dev/null
mkdir -p "$OUT"
cp "$top"/rpms/x86_64/stigctl-*.rpm "$OUT/stigctl.rpm"
contents=$(rpm -qlp "$OUT/stigctl.rpm")
if grep -qE '^/(var|usr/local)/' <<<"$contents"; then
    echo "ERROR: RPM must not ship files under /var or /usr/local" >&2
    exit 1
fi
printf '%s\n' "$contents" | sed -n 1,12p
