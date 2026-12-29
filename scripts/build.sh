#!/bin/bash
# Build one flavor: scripts/build.sh <base|server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia>
set -euo pipefail

flavor=${1:?usage: build.sh <base|server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia>}
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

REGISTRY=${REGISTRY:-localhost}
IMAGE_PREFIX=${IMAGE_PREFIX:-rocky10-bootc}
TAG=${TAG:-latest}
PODMAN=${PODMAN:-podman}
BASE_IMAGE=${BASE_IMAGE:-git.resf.org/sig_containers/rocky-bootc:10}

ref() { echo "${REGISTRY}/${IMAGE_PREFIX}-$1:${TAG}"; }

case "$flavor" in
    base)        parent=$BASE_IMAGE ;;
    server|kiosk|desktop) parent=$(ref base) ;;
    engineering) parent=$(ref desktop) ;;
    desktop-nvidia) parent=$(ref desktop) ;;
    engineering-nvidia) parent=$(ref desktop-nvidia) ;;
    *) echo "unknown flavor: $flavor" >&2; exit 2 ;;
esac

args=(build --pull=missing -f "images/${flavor}/Containerfile"
      --build-arg "BASE_IMAGE=${parent}" -t "$(ref "$flavor")")

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

if [[ "$flavor" == base ]]; then
    args+=(--build-arg "ELASTIC_AGENT_VERSION=${ELASTIC_AGENT_VERSION:-9.6.0}"
          --build-arg "STIGCTL_VERSION=${STIGCTL_VERSION:-0.2.0}"
          --build-arg "TETRAGON_IMAGE=${TETRAGON_IMAGE:-quay.io/cilium/tetragon:v1.8.0}"
          --build-arg "OPENBAO_VERSION=${OPENBAO_VERSION:-2.7.4}"
          --build-arg "OPENTOFU_VERSION=${OPENTOFU_VERSION:-1.13.12}"
          --build-arg "FLUX_VERSION=${FLUX_VERSION:-2.10.2}"
          --build-arg "KREW_VERSION=${KREW_VERSION:-0.5.0}"
          --build-arg "KUBELOGIN_VERSION=${KUBELOGIN_VERSION:-1.36.5}"
          --build-arg "TALOSCTL_VERSION=${TALOSCTL_VERSION:-1.14.8}"
          --build-arg "OMNICTL_VERSION=${OMNICTL_VERSION:-1.15.1}"
          --build-arg "SMALLSTEP_VERSION=${SMALLSTEP_VERSION:-0.73.1}"
          --build-arg "SMALLSTEP_CHANNEL=${SMALLSTEP_CHANNEL:-edge}"
          --build-arg "KUBECTL_MINOR=${KUBECTL_MINOR:-v1.38}")
    if [[ -n "${ADMIN_SSH_KEY_FILE:-}" ]]; then
        args+=(--secret "id=admin_ssh_key,src=${ADMIN_SSH_KEY_FILE}")
    fi
    if [[ -n "${ADMIN_PASSWORD_HASH:-}" ]]; then
        umask 077
        printf '%s' "$ADMIN_PASSWORD_HASH" > "$tmpdir/admin_password_hash"
        args+=(--secret "id=admin_password_hash,src=${tmpdir}/admin_password_hash")
    fi
fi

if [[ "$flavor" == desktop ]]; then
    args+=(--build-arg "PODMAN_DESKTOP_VERSION=${PODMAN_DESKTOP_VERSION:-1.31.0}"
          --build-arg "SMALLSTEP_VERSION=${SMALLSTEP_VERSION:-0.73.1}"
          --build-arg "SMALLSTEP_CHANNEL=${SMALLSTEP_CHANNEL:-edge}")
fi

if [[ "$flavor" == kiosk ]]; then
    args+=(--build-arg "KIOSK_VDI_URL=${KIOSK_VDI_URL:-https://vdi.example.com}"
           --build-arg "KIOSK_ALLOWED_DOMAINS=${KIOSK_ALLOWED_DOMAINS:-}")
fi

if [[ "$flavor" == desktop-nvidia ]]; then
    args+=(--build-arg "NVIDIA_FLAVOR=${NVIDIA_FLAVOR:-open}"
           --build-arg "NVIDIA_VERSION=${NVIDIA_VERSION:-}")
    if [[ -n "${MOK_KEY_FILE:-}" && -n "${MOK_CERT_FILE:-}" ]]; then
        args+=(--secret "id=mok_key,src=${MOK_KEY_FILE}" --secret "id=mok_cert,src=${MOK_CERT_FILE}")
    fi
fi

# Size / storage options. CI_BUILD=1 targets small CI scratch disks: no intermediate layers, squashed output, pruned builders.
CI_BUILD=${CI_BUILD:-0}
if [[ "$CI_BUILD" == 1 ]]; then
    SQUASH_BASE=${SQUASH_BASE:-1}; SQUASH_DERIVED=${SQUASH_DERIVED:-1}; BUILD_LAYERS=${BUILD_LAYERS:-0}; PRUNE_BUILDERS=${PRUNE_BUILDERS:-1}
else
    SQUASH_BASE=${SQUASH_BASE:-0}; SQUASH_DERIVED=${SQUASH_DERIVED:-0}; BUILD_LAYERS=${BUILD_LAYERS:-1}; PRUNE_BUILDERS=${PRUNE_BUILDERS:-0}
fi
[[ "$BUILD_LAYERS" == 0 ]] && args+=(--layers=false)
if [[ "$flavor" == base ]]; then
    # squash-all folds the upstream image and our changes into one layer; derived flavors still share it
    [[ "$SQUASH_BASE" == 1 ]] && args+=(--squash-all)
elif [[ "$SQUASH_DERIVED" == 1 ]]; then
    # --squash only merges the flavor's own new layers, parent layers stay shared
    args+=(--squash)
fi

cd "$repo_root"
"$PODMAN" "${args[@]}" .
# the upstream base image is kept so local reruns do not download it again
if [[ "$PRUNE_BUILDERS" == 1 ]]; then
    "$PODMAN" image prune -f >/dev/null || true
fi
