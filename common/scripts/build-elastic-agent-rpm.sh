#!/bin/bash
# Throwaway-stage helper: download, verify (GPG + SHA-512) and repackage the Elastic Agent FIPS tarball as a
# bootc-native RPM that installs immutable binaries under /usr/libexec/elastic-agent and ships no files in /var.
# Env: ELASTIC_AGENT_VERSION (default 9.6.0), OUT (default /out)
set -euo pipefail

ver=${ELASTIC_AGENT_VERSION:-9.6.0}
OUT=${OUT:-/out}
base_url=https://artifacts.elastic.co/downloads/beats/elastic-agent
key_url=https://artifacts.elastic.co/GPG-KEY-elasticsearch
key_fpr=46095ACC8548582C1A2699A9D27D666CD88E42B4
tarball=elastic-agent-fips-${ver}-linux-x86_64.tar.gz

dnf -y install rpm-build

work=$(mktemp -d)
export GNUPGHOME=$work/gnupg
install -d -m 0700 "$GNUPGHOME"

curl --fail --silent --show-error --location --proto '=https' -o "$work/key.asc" "$key_url"
gpg --show-keys --with-colons "$work/key.asc" | grep -q "^fpr:::::::::${key_fpr}:" \
    || { echo "ERROR: Elastic GPG key fingerprint mismatch" >&2; exit 1; }
gpg --batch --import "$work/key.asc"

for suffix in "" .sha512 .asc; do
    curl --fail --silent --show-error --location --proto '=https' -o "$work/${tarball}${suffix}" "${base_url}/${tarball}${suffix}"
done
(cd "$work" && sha512sum -c "${tarball}.sha512")
gpg --batch --verify "$work/${tarball}.asc" "$work/${tarball}"

tar -xzf "$work/$tarball" -C "$work"
top_dir=$(find "$work" -mindepth 1 -maxdepth 1 -type d -name 'elastic-agent-*' | head -1)
[[ -n $top_dir ]] || { echo "ERROR: extracted directory not found" >&2; exit 1; }
data_subdir=$(basename "$(find "$top_dir/data" -mindepth 1 -maxdepth 1 -type d -name 'elastic-agent-*' | head -1)")
[[ -x $top_dir/data/$data_subdir/elastic-agent && -d $top_dir/data/$data_subdir/components ]] \
    || { echo "ERROR: unexpected tarball layout" >&2; exit 1; }

stage=$work/stage
libexec=$stage/usr/libexec/elastic-agent
install -d "$libexec/data" "$stage/usr/share/elastic-agent/bin" "$stage/usr/bin" \
    "$stage/etc/elastic-agent" "$stage/usr/lib/systemd/system" "$stage/usr/lib/tmpfiles.d"
cp -a "$top_dir/data/$data_subdir" "$libexec/data/"

extra_files=()
for f in .build_hash.txt LICENSE.txt NOTICE.txt README.md manifest.yaml; do
    if [[ -f $top_dir/$f ]]; then
        cp -a "$top_dir/$f" "$libexec/$f"
        extra_files+=("/usr/libexec/elastic-agent/$f")
    fi
done

ln -s "/usr/libexec/elastic-agent/data/${data_subdir}/elastic-agent" "$stage/usr/share/elastic-agent/bin/elastic-agent"

cat > "$stage/usr/bin/elastic-agent" <<'WRAP'
#!/usr/bin/env bash
umask 0027
exec /usr/share/elastic-agent/bin/elastic-agent \
  --path.home /var/lib/elastic-agent \
  --path.config /etc/elastic-agent \
  --path.logs /var/log/elastic-agent \
  "$@"
WRAP
chmod 0755 "$stage/usr/bin/elastic-agent"

config_entries=()
declare -A config_modes=(
    [elastic-agent.yml]=0600
    [elastic-agent.reference.yml]=0644
    [otel.yml]=0600
    [.elastic-agent.active.commit]=0644
)
for f in "${!config_modes[@]}"; do
    if [[ -f $top_dir/$f ]]; then
        install -m "${config_modes[$f]}" "$top_dir/$f" "$stage/etc/elastic-agent/$f"
        config_entries+=("%config(noreplace) %attr(${config_modes[$f]},root,root) /etc/elastic-agent/$f")
    fi
done

cat > "$stage/usr/lib/systemd/system/elastic-agent.service" <<'UNIT'
[Unit]
Description=Elastic Agent (FIPS) - unified logs, metrics, and security agent
Documentation=https://www.elastic.co/elastic-agent
Wants=network-online.target
After=network-online.target
ConditionPathExists=/etc/elastic-agent/fleet.yml

[Service]
UMask=0027
Environment="GODEBUG=madvdontneed=1"
Environment="BEAT_CONFIG_OPTS=-c /etc/elastic-agent/elastic-agent.yml"
ExecStart=/usr/bin/elastic-agent run --environment systemd $BEAT_CONFIG_OPTS
Restart=always
KillMode=process

[Install]
WantedBy=multi-user.target
UNIT

lp=/var/lib/elastic-agent/data/${data_subdir}
ux=/usr/libexec/elastic-agent/data/${data_subdir}
cat > "$stage/usr/lib/tmpfiles.d/elastic-agent.conf" <<TMPFILES
d  /var/lib/elastic-agent        0750 root root -
d  /var/lib/elastic-agent/data   0750 root root -
d  ${lp}   0750 root root -
d  /var/lib/elastic-agent/state  0750 root root -
d  /var/log/elastic-agent        0750 root root -
L+ ${lp}/elastic-agent    - - - - ${ux}/elastic-agent
L+ ${lp}/components       - - - - ${ux}/components
L+ ${lp}/package.version  - - - - ${ux}/package.version
TMPFILES
chmod 0644 "$stage/usr/lib/systemd/system/elastic-agent.service" "$stage/usr/lib/tmpfiles.d/elastic-agent.conf"

top=$work/rpmbuild
mkdir -p "$top"
{
    cat <<SPEC
%global debug_package %{nil}
%global __os_install_post %{nil}
%global _build_id_links none
AutoReqProv: no
Name: elastic-agent-fips
Version: ${ver}
Release: 1.bootc
Summary: Elastic Agent (FIPS 140-3 distribution) packaged for bootc
License: Elastic-2.0
BuildArch: x86_64
Provides: elastic-agent = ${ver}

%description
Elastic Agent FIPS distribution with immutable binaries in /usr/libexec/elastic-agent.
Writable state lives in /var/lib/elastic-agent (created by tmpfiles.d).

%install
cp -a ${stage}/. %{buildroot}/

%files
%defattr(-,root,root,-)
/usr/libexec/elastic-agent
/usr/share/elastic-agent
%attr(0755,root,root) /usr/bin/elastic-agent
/usr/lib/systemd/system/elastic-agent.service
/usr/lib/tmpfiles.d/elastic-agent.conf
%dir /etc/elastic-agent
SPEC
    printf '%s\n' "${config_entries[@]}"
} > "$top/elastic-agent-fips.spec"

rpmbuild -bb --define "_topdir $top" --define "_rpmdir $top/rpms" "$top/elastic-agent-fips.spec"
mkdir -p "$OUT"
cp "$top"/rpms/x86_64/elastic-agent-fips-*.rpm "$OUT/elastic-agent-fips.rpm"
contents=$(rpm -qlp "$OUT/elastic-agent-fips.rpm")
if grep -q '^/var/' <<<"$contents"; then
    echo "ERROR: RPM must not ship files under /var" >&2
    exit 1
fi
printf '%s\n' "$contents" | sed -n 1,20p
