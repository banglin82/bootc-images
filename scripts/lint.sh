#!/bin/bash
# Policy checks for one built image: scripts/lint.sh <flavor>
set -euo pipefail

flavor=${1:?usage: lint.sh <flavor>}
REGISTRY=${REGISTRY:-localhost}
IMAGE_PREFIX=${IMAGE_PREFIX:-rocky10-bootc}
TAG=${TAG:-latest}
PODMAN=${PODMAN:-podman}
image="${REGISTRY}/${IMAGE_PREFIX}-${flavor}:${TAG}"

echo "== lint ${image}"
"$PODMAN" image exists "$image" || { echo "image not found: $image" >&2; exit 1; }

check_script='
set -euo pipefail
flavor=$1
ok() { printf "  ok   %s\n" "$1"; }
absent() { local p; for p in "$@"; do ! rpm -q "$p" >/dev/null 2>&1 || return 1; done; }
fail() { printf "  FAIL %s\n" "$1" >&2; exit 1; }

bootc container lint --fatal-warnings && ok "bootc container lint"

[[ $(update-crypto-policies --show) == FIPS ]] && ok "crypto policy FIPS" || fail "crypto policy"
[[ -f /usr/lib/bootc/kargs.d/01-fips.toml ]] && ok "01-fips.toml" || fail "01-fips.toml"
for i in /usr/lib/modules/*/initramfs.img; do
    listing=$(lsinitrd "$i" 2>/dev/null || true)
    grep -qE "(^|/)fips\.sh$" <<<"$listing" && ok "initramfs fips module ($(basename "$(dirname "$i")"))" || fail "initramfs fips"
done

grep -qx "SELINUX=enforcing" /etc/selinux/config && ok "SELINUX=enforcing" || fail "selinux config"
grep -qx "SELINUXTYPE=targeted" /etc/selinux/config && ok "SELINUXTYPE=targeted" || fail "selinux type"
[[ -f /usr/lib/bootc/kargs.d/02-selinux.toml ]] && ok "02-selinux.toml" || fail "02-selinux.toml"
[[ ! -e /var/lib/selinux ]] && ok "/var/lib/selinux absent" || fail "/var/lib/selinux present"
! grep -rqE "^d /var/lib/(selinux|rpm)([[:space:]]|/)" /usr/lib/tmpfiles.d/rocky-bootc-var-*.conf && ok "no tmpfiles collision with /var/lib/{selinux,rpm}" || fail "tmpfiles collision with /var/lib/{selinux,rpm}"

[[ $(systemctl is-enabled fapolicyd.service) == enabled ]] && ok "fapolicyd enabled" || fail "fapolicyd enabled"
fapolicyd-cli --check-config >/dev/null && ok "fapolicyd-cli --check-config" || fail "fapolicyd config"
fagenrules --check >/dev/null 2>&1 && ok "fagenrules --check" || fail "fagenrules --check"
[[ -f /etc/fapolicyd/rules.d/25-containers.rules ]] && ok "25-containers.rules" || fail "25-containers.rules"
[[ -f /usr/lib/systemd/system/fapolicyd.service.d/10-bootc-trustdb-sync.conf ]] && ok "trustdb sync drop-in" || fail "trustdb sync drop-in"
[[ -x /usr/libexec/fapolicyd-bootc-sync.sh ]] && ok "trustdb sync script" || fail "trustdb sync script"
if [[ $flavor == engineering || $flavor == engineering-nvidia ]]; then
    [[ -f /etc/fapolicyd/rules.d/30-engineering.rules ]] && ok "30-engineering.rules" || fail "30-engineering.rules"
fi

ssh-keygen -q -t ecdsa -N "" -f /run/hk; sshd -T -h /run/hk -C user=aiadmin,host=h,addr=127.0.0.1 2>/dev/null | grep -qx "permitrootlogin no" && ok "sshd permitrootlogin no" || fail "sshd permitrootlogin"
id -nG aiadmin | tr " " "\n" | grep -qx wheel && ok "aiadmin in wheel" || fail "aiadmin in wheel"
id -nG aiadmin | tr " " "\n" | grep -qx tss && ok "aiadmin in tss" || fail "aiadmin in tss"
[[ ! -e /var/home/aiadmin ]] && ok "/var/home/aiadmin absent" || fail "/var/home/aiadmin present"
grep -q "^C /var/home/aiadmin/.bashrc " /usr/lib/tmpfiles.d/10-admin-home.conf && ok "aiadmin home seeded from skel" || fail "aiadmin home seeding"
! id admin >/dev/null 2>&1 && ok "no admin user" || fail "admin user exists"
getent shadow aiadmin | cut -d: -f2 | grep -qE "^[$](6|5|y)[$]|^!" && ok "aiadmin has a password hash" || fail "aiadmin password hash"
semanage login -l | grep -qE "^%wheel[[:space:]]+staff_u" && ok "%wheel mapped to staff_u" || fail "%wheel selinux mapping"
[[ $(stat -c "%G" /etc/fapolicyd/trust.d) == fapolicyd ]] && ok "trust.d group fapolicyd" || fail "trust.d group"
rpm -q stigctl >/dev/null && test -x /usr/bin/stigctl && ok "$(stigctl version 2>&1 | head -1)" || fail "stigctl"
stigctl --content-root /usr/share/stigctl exceptions lint rhel10:v1r3 >/dev/null 2>&1 && ok "stigctl exceptions lint" || fail "stigctl exceptions lint"
[[ -f /usr/share/stigctl/profiles/bootc-base.yaml ]] && ok "stigctl profiles installed" || fail "stigctl profiles"
absent openscap-scanner scap-security-guide && ok "no OpenSCAP scanner/content" || fail "OpenSCAP present"
rpm -q elastic-agent-fips >/dev/null && ok "elastic-agent-fips installed" || fail "elastic-agent-fips"
ea_version=$(elastic-agent version --binary-only 2>&1 || true)
grep -q "fips-distribution: true" <<<"$ea_version" && ok "elastic-agent FIPS: $ea_version" || fail "elastic-agent fips-distribution"
grep -q "^ConditionPathExists=/etc/elastic-agent/fleet.yml" /usr/lib/systemd/system/elastic-agent.service && ok "elastic-agent fleet condition" || fail "elastic-agent unit"
[[ $(systemctl is-enabled elastic-agent.service) == enabled ]] && ok "elastic-agent enabled" || fail "elastic-agent enabled"
grep -q "/usr/libexec/elastic-agent/" /usr/lib/tmpfiles.d/elastic-agent.conf && ok "elastic-agent tmpfiles" || fail "elastic-agent tmpfiles"
[[ -z $(find /tmp /var/tmp /run -maxdepth 2 -name "elastic-agent*" 2>/dev/null) ]] && ok "no elastic build leftovers" || fail "elastic build leftovers"
absent tetragon && ok "no host tetragon RPM" || fail "tetragon RPM present"
[[ -f /usr/share/containers/systemd/tetragon.container ]] && ok "tetragon quadlet" || fail "tetragon quadlet"
quadlet_out=$(/usr/libexec/podman/quadlet -dryrun -no-kmsg-log 2>&1 || true)
grep -q "^---tetragon.service---" <<<"$quadlet_out" && ! grep -qi error <<<"$quadlet_out" && ok "quadlet generates tetragon.service" || fail "quadlet dryrun: $quadlet_out"
[[ -f /usr/lib/tmpfiles.d/tetragon.conf ]] && rpm -qf /usr/bin/tetra >/dev/null && ok "tetragon tmpfiles, tetra owned by $(rpm -qf /usr/bin/tetra)" || fail "tetragon tmpfiles / tetra wrapper"
rpm -q podman passt shadow-utils-subid >/dev/null && ok "$(podman --version)" || fail "podman packages"
grep -q "^user.max_user_namespaces" /etc/sysctl.d/99-rootless-podman.conf && [[ -f /etc/containers/containers.conf.d/10-rootless.conf ]] && ok "rootless podman config" || fail "rootless podman config"
[[ $(systemctl --global is-enabled podman.socket) == enabled ]] && ok "podman.socket enabled globally" || fail "podman.socket global"
grep -q "^aiadmin:" /etc/subuid && grep -q "^aiadmin:" /etc/subgid && ok "aiadmin subuid/subgid" || fail "aiadmin subuid/subgid"
git --version >/dev/null && ok "$(git --version)" || fail "git"
bao version >/dev/null && ok "$(bao version | head -1 | cut -d" " -f1-2)" || fail "bao"
tofu version >/dev/null && ok "$(tofu version | head -1)" || fail "tofu"
flux version --client >/dev/null && ok "$(flux version --client | head -1)" || fail "flux"
kubectl krew version >/dev/null && ok "kubectl krew" || fail "kubectl krew"
kubectl oidc-login --version >/dev/null && kubelogin --version >/dev/null && ok "$(kubelogin --version)" || fail "kubelogin"
talosctl version --client --short >/dev/null && ok "talosctl: $(talosctl version --client --short | tail -1)" || fail "talosctl"
omnictl --version >/dev/null && ok "$(omnictl --version)" || fail "omnictl"
rpm -q step-agent >/dev/null && test -x /usr/bin/step-agent && id step-agent >/dev/null && [[ -f /etc/pkcs11/modules/step-agent.module ]] && ok "$(rpm -q step-agent), user step-agent" || fail "step-agent"
[[ $(systemctl is-enabled step-agent.service) == enabled && $(systemctl is-enabled step-agent-pkcs11.socket) == enabled ]] && ok "step-agent service and pkcs11 socket enabled" || fail "step-agent enablement"
step-agent version >/dev/null 2>&1 || step-agent --version >/dev/null 2>&1 && ok "step-agent runs" || fail "step-agent cli"
rpm -q base-cli-tools >/dev/null && absent epel-release && ok "base-cli-tools RPM, no epel-release" || fail "base-cli-tools / epel-release"
case $flavor in desktop|desktop-nvidia|engineering|engineering-nvidia)
    rpm -q rocky-backgrounds >/dev/null && [[ -f /usr/share/gnome-background-properties/desktop-backgrounds-default.xml ]] && ok "rocky-backgrounds" || fail "rocky-backgrounds"
    [[ -f /usr/share/backgrounds/custom/default.svg && -f /usr/share/gnome-background-properties/custom-wallpaper.xml ]] && ok "custom wallpaper files" || fail "custom wallpaper files"
    bg=$(dconf read /org/gnome/desktop/background/picture-uri); bg=${bg#?}; bg=${bg%?}
    bgd=$(dconf read /org/gnome/desktop/background/picture-uri-dark); bgd=${bgd#?}; bgd=${bgd%?}
    [[ $bg == file:///usr/share/backgrounds/custom/default.svg && $bgd == "$bg" ]] && ok "custom wallpaper dconf default" || fail "custom wallpaper dconf default"
    ! grep -rqs "org/gnome/desktop/background" /etc/dconf/db/local.d/locks/ && ok "wallpaper not locked" || fail "wallpaper is locked"
    cb=classification-banner@gnome-shell-extensions.gcampax.github.com
    rpm -q gnome-shell-extension-classification-banner >/dev/null && [[ -f /usr/share/gnome-shell/extensions/$cb/metadata.json ]] && ok "classification banner extension" || fail "classification banner extension"
    dconf read /org/gnome/shell/enabled-extensions | grep -q "$cb" && [[ -n $(dconf read /org/gnome/shell/extensions/classification-banner/message) ]] && ok "classification banner dconf" || fail "classification banner dconf"
    grep -qx "system-db:distro" /etc/dconf/profile/gdm && grep -qx "system-db:local" /etc/dconf/profile/gdm && ok "gdm profile reads local and distro" || fail "gdm profile"
    rpm -q podman-desktop >/dev/null && test -x /usr/bin/podman-desktop && [[ -f /usr/share/applications/podman-desktop.desktop ]] && ok "podman-desktop: $(rpm -q podman-desktop)" || fail "podman-desktop"
    pd_missing=$(ldd /usr/libexec/podman-desktop/podman-desktop 2>&1 | grep "not found" || true)
    [[ -z $pd_missing ]] && ok "podman-desktop has no missing libraries" || fail "podman-desktop missing libs: $pd_missing"
    [[ ! -u /usr/libexec/podman-desktop/chrome-sandbox ]] && ok "chrome-sandbox not SUID" || fail "chrome-sandbox SUID"
    rpm -q step-desktop >/dev/null && test -x /usr/bin/step-desktop && [[ -f /usr/share/applications/smallstep.desktop ]] && ok "$(rpm -q step-desktop)" || fail "step-desktop"
    sd_missing=$(ldd /usr/bin/step-desktop 2>&1 | grep "not found" || true)
    [[ -z $sd_missing ]] && ok "step-desktop has no missing libraries" || fail "step-desktop missing libs: $sd_missing"
    jq --version >/dev/null && yq --version >/dev/null && gh --version >/dev/null && ok "$(jq --version), $(yq --version | head -1), $(gh --version | head -1)" || fail "jq/yq/gh"
    absent epel-release && ok "no epel-release" || fail "epel-release present" ;;
esac
case $flavor in base|server|kiosk) absent rocky-backgrounds gnome-shell-extension-classification-banner && ok "no classification banner" || fail "classification banner present" ;; esac
case $flavor in kiosk) absent podman-desktop step-desktop && ok "no podman-desktop/step-desktop" || fail "desktop apps present (podman-desktop/step-desktop)" ;; esac
case $flavor in base|server) absent podman-desktop step-desktop xorg-x11-server-Xwayland cups && ok "no podman-desktop/Xwayland/cups" || fail "podman-desktop/Xwayland/cups present" ;; esac
rpm -q kubectl >/dev/null && kubectl version --client >/dev/null 2>&1 && ok "kubectl: $(kubectl version --client 2>&1 | head -1)" || fail "kubectl"
rpm -q Lmod >/dev/null && absent epel-release && ok "$(rpm -q Lmod), no epel-release" || fail "Lmod / epel-release"
lmod_version=$(bash -lc "type module >/dev/null && module --version" 2>&1 || true)
grep -q "Modules based on Lua" <<<"$lmod_version" && ok "module command works" || fail "module command: $lmod_version"
[[ -d /etc/modulefiles && -d /usr/share/modulefiles ]] && ok "modulefiles dirs" || fail "modulefiles dirs"
rpm -q tmux >/dev/null && [[ $(getent passwd aiadmin | cut -d: -f7) == /bin/bash ]] && ok "tmux installed, aiadmin shell /bin/bash" || fail "tmux / admin shell"
! grep -rqE "exec +tmux|^[[:space:]]*tmux( |$)" /etc/bashrc /etc/profile /etc/profile.d/ && ok "tmux not auto-started" || fail "tmux auto-started"
visudo -c >/dev/null && ok "visudo -c" || fail "visudo"

rpm -q sssd krb5-workstation pcsc-lite pcsc-lite-ccid opensc >/dev/null && ok "identity packages" || fail "identity packages"
[[ $(systemctl is-enabled pcscd.socket) == enabled ]] && ok "pcscd.socket enabled" || fail "pcscd.socket"
[[ $(systemctl is-enabled sssd.service) == enabled ]] && ok "sssd enabled" || fail "sssd"
authselect current | grep -q "with-smartcard" && ok "authselect with-smartcard" || fail "authselect"

case $flavor in
    server) [[ $(systemctl get-default) == multi-user.target ]] && ok "default target multi-user" || fail "default target" ;;
    desktop|engineering|kiosk|desktop-nvidia|engineering-nvidia)
        [[ $(systemctl get-default) == graphical.target ]] && ok "default target graphical" || fail "default target"
        [[ $(systemctl is-enabled gdm.service) == enabled ]] && ok "gdm enabled" || fail "gdm" ;;
esac
if [[ $flavor == kiosk ]]; then
    grep -qx "system-db:local" /etc/dconf/profile/gdm && ok "kiosk gdm profile reads local" || fail "kiosk gdm profile"
    rpm -q gnome-kiosk firefox >/dev/null && ok "gnome-kiosk and firefox installed" || fail "kiosk packages"
    absent nautilus ptyxis gnome-text-editor && ok "no desktop apps" || fail "desktop apps present"
    [[ $(ls /usr/share/wayland-sessions) == vdi-kiosk.desktop ]] && ok "sole wayland session" || fail "wayland sessions"
    [[ -z $(ls /usr/share/xsessions 2>/dev/null) ]] && ok "no xsessions" || fail "xsessions"
    for f in /usr/share/gnome-session/sessions/vdi-kiosk.session \
             /usr/lib/systemd/user/gnome-session@vdi-kiosk.target.d/session.conf \
             /usr/lib/systemd/user/org.vdi.KioskBrowser.service /etc/vdi-kiosk.conf \
             /usr/share/applications/org.vdi.KioskBrowser.desktop; do
        [[ -f $f ]] && ok "$f" || fail "$f"
    done
    grep -q "^Restart=always" /usr/lib/systemd/user/org.vdi.KioskBrowser.service && grep -q "^StartLimitIntervalSec=0" /usr/lib/systemd/user/org.vdi.KioskBrowser.service && ok "kiosk service restart policy" || fail "kiosk service"
    python3 - <<PY && ok "firefox policy" || fail "firefox policy"
import json
p = json.load(open("/etc/firefox/policies/policies.json"))["policies"]
assert p["Homepage"]["Locked"] is True and p["DisableDeveloperTools"] is True
assert p["ExtensionSettings"]["*"]["installation_mode"] == "blocked"
assert p["Certificates"]["ImportEnterpriseRoots"] is True
assert p["SecurityDevices"]["Add"]["OpenSC PKCS#11"] == "/usr/lib64/pkcs11/opensc-pkcs11.so"
PY
    python3 -m json.tool /etc/firefox/policies/policies.json >/dev/null && ok "policies.json valid JSON" || fail "policies.json"
    grep -q "^system-db:local" /etc/dconf/profile/gnomekiosk && ok "gnomekiosk profile includes local" || fail "gnomekiosk profile"
    [[ -s /etc/dconf/db/local && -s /etc/dconf/db/gdm ]] && ok "dconf databases compiled" || fail "dconf databases"
fi
if [[ $flavor == desktop-nvidia || $flavor == engineering-nvidia ]]; then
    kdirs=(/usr/lib/modules/*/)
    [[ ${#kdirs[@]} -eq 1 ]] && ok "exactly one kernel" || fail "multiple kernels"
    kver=$(basename "${kdirs[0]}")
    for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm; do
        [[ -n $(find "/usr/lib/modules/$kver" -name "$m.ko*" -print -quit) ]] && ok "$m.ko present" || fail "$m.ko"
        grep -qE "/$m\.ko" "/usr/lib/modules/$kver/modules.dep" && ok "$m in modules.dep" || fail "$m modules.dep"
    done
    modinfo -k "$kver" nvidia >/dev/null && ok "modinfo nvidia ($kver)" || fail "modinfo nvidia"
    test -x /usr/bin/nvidia-smi && ok "nvidia-smi" || fail "nvidia-smi"
    rpm -q nvidia-driver nvidia-driver-libs nvidia-driver-cuda nvidia-driver-selinux kmod-nvidia-prebuilt >/dev/null && ok "nvidia packages" || fail "nvidia packages"
    [[ -f /usr/lib/bootc/kargs.d/20-nvidia.toml ]] && ok "20-nvidia.toml" || fail "20-nvidia.toml"
    [[ -f /etc/modprobe.d/blacklist-nouveau.conf ]] && ok "nouveau blacklist" || fail "nouveau blacklist"
    initrd_listing=$(lsinitrd "/usr/lib/modules/$kver/initramfs.img" 2>/dev/null || true)
    ! grep -q "nouveau.ko" <<<"$initrd_listing" && ok "nouveau not in initramfs" || fail "nouveau in initramfs"
    absent dkms kernel-devel epel-release && ok "no dkms/kernel-devel/epel-release" || fail "build tooling present"
    if [[ $flavor == desktop-nvidia ]]; then
        absent gcc && ok "no gcc" || fail "gcc present"
    fi
    [[ $(systemctl is-enabled nvidia-persistenced.service) == enabled ]] && ok "nvidia-persistenced enabled" || fail "nvidia-persistenced"
fi
if [[ $flavor == engineering || $flavor == engineering-nvidia ]]; then
    rpm -q code >/dev/null && test -x /usr/bin/code && ok "vscode: $(rpm -q code)" || fail "vscode"
    python3 --version | grep -q "^Python 3\.12\." && ok "$(python3 --version)" || fail "python 3.12"
    pip3 --version >/dev/null && ok "pip3 works" || fail "pip3"
fi
'

"$PODMAN" run --rm --net=none --entrypoint /bin/bash "$image" -c "$check_script" _ "$flavor"
