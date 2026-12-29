#!/bin/bash
# Throwaway-stage helper: download, checksum-verify and package static CLI tools as one bootc-native RPM
# (all binaries in /usr/bin): OpenBao, OpenTofu, Flux v2, krew, kubelogin, talosctl, omnictl.
# Env: OPENBAO_VERSION OPENTOFU_VERSION FLUX_VERSION KREW_VERSION KUBELOGIN_VERSION TALOSCTL_VERSION OMNICTL_VERSION, OUT (/out)
set -euo pipefail

OPENBAO_VERSION=${OPENBAO_VERSION:-2.7.4}
OPENTOFU_VERSION=${OPENTOFU_VERSION:-1.13.12}
FLUX_VERSION=${FLUX_VERSION:-2.10.2}
KREW_VERSION=${KREW_VERSION:-0.5.0}
KUBELOGIN_VERSION=${KUBELOGIN_VERSION:-1.36.5}
TALOSCTL_VERSION=${TALOSCTL_VERSION:-1.14.8}
OMNICTL_VERSION=${OMNICTL_VERSION:-1.15.1}
OUT=${OUT:-/out}

work=$(mktemp -d)
stage=$work/stage
install -d "$stage/usr/bin" "$stage/usr/share/bash-completion/completions"

fetch() { curl --retry 3 --retry-all-errors --connect-timeout 30 --max-time 600 --fail --silent --show-error --location --proto '=https' -o "$2" "$1"; }

# verify <file> <checksum-file>: accepts "<hash>  <name>" / "<hash> *<name>" lists or a bare single hash
verify() {
    local file=$1 sums=$2 name expected actual
    name=$(basename "$file")
    expected=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1; exit }' "$sums")
    if [[ -z $expected && $(grep -c . "$sums") -eq 1 && $(awk '{print NF}' "$sums") -eq 1 ]]; then
        expected=$(awk '{print $1}' "$sums")
    fi
    [[ -n $expected ]] || { echo "ERROR: no checksum for $name in $sums" >&2; exit 1; }
    actual=$(sha256sum "$file" | awk '{print $1}')
    [[ $actual == "$expected" ]] || { echo "ERROR: checksum mismatch for $name" >&2; exit 1; }
    echo "verified $name"
}

download() { # download <dir> <url> <checksum-url>
    mkdir -p "$work/$1"
    fetch "$2" "$work/$1/$(basename "$2")"
    fetch "$3" "$work/$1/$(basename "$3")"
    verify "$work/$1/$(basename "$2")" "$work/$1/$(basename "$3")"
}

gh=https://github.com

download openbao "$gh/openbao/openbao/releases/download/v${OPENBAO_VERSION}/openbao_${OPENBAO_VERSION}_linux_amd64.tar.gz" \
    "$gh/openbao/openbao/releases/download/v${OPENBAO_VERSION}/checksums.txt"
tar -xzf "$work/openbao/openbao_${OPENBAO_VERSION}_linux_amd64.tar.gz" -C "$work/openbao" bao
install -m 0755 "$work/openbao/bao" "$stage/usr/bin/bao"

download opentofu "$gh/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}_linux_amd64.tar.gz" \
    "$gh/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}_SHA256SUMS"
tar -xzf "$work/opentofu/tofu_${OPENTOFU_VERSION}_linux_amd64.tar.gz" -C "$work/opentofu" tofu
install -m 0755 "$work/opentofu/tofu" "$stage/usr/bin/tofu"

download flux "$gh/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_linux_amd64.tar.gz" \
    "$gh/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_checksums.txt"
tar -xzf "$work/flux/flux_${FLUX_VERSION}_linux_amd64.tar.gz" -C "$work/flux" flux
install -m 0755 "$work/flux/flux" "$stage/usr/bin/flux"
"$work/flux/flux" completion bash > "$stage/usr/share/bash-completion/completions/flux"

download krew "$gh/kubernetes-sigs/krew/releases/download/v${KREW_VERSION}/krew-linux_amd64.tar.gz" \
    "$gh/kubernetes-sigs/krew/releases/download/v${KREW_VERSION}/krew-linux_amd64.tar.gz.sha256"
tar -xzf "$work/krew/krew-linux_amd64.tar.gz" -C "$work/krew"
install -m 0755 "$work/krew/krew-linux_amd64" "$stage/usr/bin/kubectl-krew"

download kubelogin "$gh/int128/kubelogin/releases/download/v${KUBELOGIN_VERSION}/kubelogin_linux_amd64.zip" \
    "$gh/int128/kubelogin/releases/download/v${KUBELOGIN_VERSION}/kubelogin_linux_amd64.zip.sha256"
python3 -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract('kubelogin', sys.argv[2])" \
    "$work/kubelogin/kubelogin_linux_amd64.zip" "$work/kubelogin"
install -m 0755 "$work/kubelogin/kubelogin" "$stage/usr/bin/kubectl-oidc_login"
ln -s kubectl-oidc_login "$stage/usr/bin/kubelogin"

download talosctl "$gh/siderolabs/talos/releases/download/v${TALOSCTL_VERSION}/talosctl-linux-amd64" \
    "$gh/siderolabs/talos/releases/download/v${TALOSCTL_VERSION}/sha256sum.txt"
install -m 0755 "$work/talosctl/talosctl-linux-amd64" "$stage/usr/bin/talosctl"
"$stage/usr/bin/talosctl" completion bash > "$stage/usr/share/bash-completion/completions/talosctl"

download omnictl "$gh/siderolabs/omni/releases/download/v${OMNICTL_VERSION}/omnictl-linux-amd64" \
    "$gh/siderolabs/omni/releases/download/v${OMNICTL_VERSION}/sha256sum.txt"
install -m 0755 "$work/omnictl/omnictl-linux-amd64" "$stage/usr/bin/omnictl"
"$stage/usr/bin/omnictl" completion bash > "$stage/usr/share/bash-completion/completions/omnictl" \
    || rm -f "$stage/usr/share/bash-completion/completions/omnictl"

cat > "$stage/usr/bin/tetra" <<'TETRA'
#!/bin/sh
exec podman exec -i tetragon tetra "$@"
TETRA
chmod 0755 "$stage/usr/bin/tetra"

chmod 0644 "$stage"/usr/share/bash-completion/completions/*

top=$work/rpmbuild
mkdir -p "$top"
cat > "$top/base-cli-tools.spec" <<SPEC
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
AutoReqProv: no
Name: base-cli-tools
Version: 1.0
Release: 1.bootc
Summary: Static CLI tools (OpenBao, OpenTofu, Flux, krew, kubelogin, talosctl, omnictl) for bootc
License: Various open-source licenses
BuildArch: x86_64

%description
bao ${OPENBAO_VERSION}, tofu ${OPENTOFU_VERSION}, flux ${FLUX_VERSION}, krew ${KREW_VERSION}, kubelogin ${KUBELOGIN_VERSION},
talosctl ${TALOSCTL_VERSION}, omnictl ${OMNICTL_VERSION}.

%install
cp -a ${stage}/. %{buildroot}/

%files
%defattr(-,root,root,-)
%attr(0755,root,root) /usr/bin/bao
%attr(0755,root,root) /usr/bin/tofu
%attr(0755,root,root) /usr/bin/flux
%attr(0755,root,root) /usr/bin/kubectl-krew
%attr(0755,root,root) /usr/bin/kubectl-oidc_login
/usr/bin/kubelogin
%attr(0755,root,root) /usr/bin/talosctl
%attr(0755,root,root) /usr/bin/omnictl
%attr(0755,root,root) /usr/bin/tetra
/usr/share/bash-completion/completions/*
SPEC
rpmbuild -bb --define "_topdir $top" --define "_rpmdir $top/rpms" "$top/base-cli-tools.spec"
mkdir -p "$OUT"
cp "$top"/rpms/x86_64/base-cli-tools-*.rpm "$OUT/base-cli-tools.rpm"
contents=$(rpm -qlp "$OUT/base-cli-tools.rpm")
if grep -qE '^/(var|usr/local)/' <<<"$contents"; then
    echo "ERROR: RPM must not ship files under /var or /usr/local" >&2
    exit 1
fi
printf '%s\n' "$contents"
