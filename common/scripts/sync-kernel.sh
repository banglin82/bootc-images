#!/bin/bash
# Keep exactly one kernel in /usr/lib/modules and make sure matching kernel-devel exists.
# Usage: sync-kernel.sh [target-kver]
#   no argument: keep the installed kernel when kernel-devel for it is still published,
#                otherwise upgrade to the latest Rocky kernel (the upstream bootc base can lag a point release)
#   target-kver: upgrade/keep so that the installed kernel is exactly that version
set -euo pipefail

target=${1:-}

current_kver() {
    local dirs=(/usr/lib/modules/*/)
    [[ ${#dirs[@]} -eq 1 && -d ${dirs[0]} ]] || { echo "ERROR: expected exactly one kernel in /usr/lib/modules" >&2; exit 1; }
    basename "${dirs[0]}"
}

kver=$(current_kver)
pkgs=(kernel kernel-core kernel-modules kernel-modules-core)
rpm -q kernel-modules-extra >/dev/null 2>&1 && pkgs+=(kernel-modules-extra)

if [[ -n $target ]]; then
    [[ $kver == "$target" ]] && { echo "kernel already $target"; exit 0; }
    dnf -y upgrade "${pkgs[@]/%/-${target%.*}}"
else
    if dnf -q list --available "kernel-devel-${kver%.*}" >/dev/null 2>&1; then
        echo "kernel-devel for $kver is available; keeping the installed kernel"
        exit 0
    fi
    dnf -y upgrade "${pkgs[@]}"
fi

kver=$(current_kver)
if [[ -n $target && $kver != "$target" ]]; then
    echo "ERROR: kernel is $kver, expected $target" >&2
    exit 1
fi
echo "kernel is now $kver"

find /boot -mindepth 1 -delete
dnf clean all
