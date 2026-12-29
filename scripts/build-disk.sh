#!/bin/bash
# Build a disk image or installer ISO with bootc-image-builder:
#   scripts/build-disk.sh <server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia> [qcow2|raw|iso]   (default: qcow2)
# 'anaconda-iso' is accepted as an alias for 'iso'. Output goes to output/<flavor>-<type>/.
# Needs a rootful Podman (bootc-image-builder requires privileges). The image
# must exist in root's container storage; this script copies it over first.
set -euo pipefail

flavor=${1:?usage: build-disk.sh <server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia> [qcow2|raw|iso]}
type=${2:-${DISK_TYPE:-qcow2}}
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REGISTRY=${REGISTRY:-localhost}
IMAGE_PREFIX=${IMAGE_PREFIX:-rocky10-bootc}
TAG=${TAG:-latest}
PODMAN=${PODMAN:-podman}
BIB_IMAGE=${BIB_IMAGE:-quay.io/centos-bootc/bootc-image-builder:latest}
ISO_BASEOS_REPO=${ISO_BASEOS_REPO:-https://dl.rockylinux.org/pub/rocky/10/BaseOS/x86_64/os/}
ISO_APPSTREAM_REPO=${ISO_APPSTREAM_REPO:-https://dl.rockylinux.org/pub/rocky/10/AppStream/x86_64/os/}
image="${REGISTRY}/${IMAGE_PREFIX}-${flavor}:${TAG}"

case "$type" in
    anaconda-iso) type=iso ;;
    qcow2|raw|iso) ;;
    *) echo "unknown type: $type (qcow2|raw|iso)" >&2; exit 2 ;;
esac

case "$flavor" in
    server)              disk_config=disk-configs/server.toml ;;
    kiosk)               disk_config=disk-configs/kiosk.toml ;;
    desktop|desktop-nvidia|engineering|engineering-nvidia) disk_config=disk-configs/workstation.toml ;;
    *) echo "unknown flavor: $flavor" >&2; exit 2 ;;
esac

if [[ "$type" == iso ]]; then
    config=disk-configs/iso-${flavor%-nvidia}.toml
    # bootc-image-builder embeds point-release repo maps and may lag behind new
    # Rocky 10.x point releases (e.g. rocky-10.3); --force-repo tracks /10/.
    bib_args=(
        --type anaconda-iso
        --config /config.toml
        --force-repo "$ISO_BASEOS_REPO"
        --force-repo "$ISO_APPSTREAM_REPO"
    )
else
    config=$disk_config
    bib_args=(--type "$type" --rootfs xfs --config /config.toml)
fi

tmp_config=
trap 'if [[ -n "$tmp_config" ]]; then rm -f "$tmp_config"; fi' EXIT

if [[ "$type" == iso ]]; then
    luks=${LUKS_PASSPHRASE:-}
    if [[ -n "${LUKS_PASSPHRASE_FILE:-}" ]]; then
        luks=$(<"$LUKS_PASSPHRASE_FILE")
        luks=${luks%$'\n'}
    fi
    if [[ -n "$luks" ]]; then
        tmp_config=$(mktemp)
        chmod 0600 "$tmp_config"
        LUKS_VALUE=$luks python3 - "${repo_root}/${config}" "$tmp_config" <<'PY'
import os, sys
src, dst = sys.argv[1:]
default = '--passphrase="ChangeMe-Initial-LUKS!"'
default_pass = "LUKS_PASS='ChangeMe-Initial-LUKS!'"
value = os.environ["LUKS_VALUE"]
text = open(src).read()
for marker in (default, default_pass):
    if marker not in text:
        sys.exit("default passphrase marker not found in " + src)

def toml_escape(s):
    return s.replace("\\", "\\\\").replace('"', '\\"')

if value == "prompt":
    text = text.replace(" " + default, "").replace(default_pass, "LUKS_PASS=''")
else:
    shell_quoted = "'" + value.replace("'", "'\\''") + "'"
    text = text.replace(default, '--passphrase="%s"' % toml_escape(value))
    text = text.replace(default_pass, "LUKS_PASS=" + toml_escape(shell_quoted))
open(dst, "w").write(text)
PY
    fi
fi
config_mount=${tmp_config:-${repo_root}/${config}}

out_dir="${repo_root}/output/${flavor}-${type}"
bib_store=${BIB_STORE_DIR:-${repo_root}/output/.bib-store}
bib_rpmmd=${BIB_RPMMD_DIR:-${repo_root}/output/.bib-rpmmd}
mkdir -p "$out_dir" "$bib_store" "$bib_rpmmd"

src_id=$("$PODMAN" image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)
dst_id=$(sudo "$PODMAN" image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)
if [[ -n "$src_id" && "$src_id" != "$dst_id" ]]; then
    echo "Syncing $image to rootful Podman storage..."
    "$PODMAN" save "$image" | sudo "$PODMAN" load
fi

sudo "$PODMAN" run --rm -it --privileged --pull=newer \
    --security-opt label=type:unconfined_t \
    -v "${config_mount}:/config.toml:ro" \
    -v "${out_dir}:/output" \
    -v "${bib_store}:/store" \
    -v "${bib_rpmmd}:/rpmmd" \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    "$BIB_IMAGE" \
    "${bib_args[@]}" \
    "$image"

echo "output: ${out_dir}"
