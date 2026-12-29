#!/bin/bash
# Sign (and verify) a pushed image with cosign.
# Usage: ci/sign-image.sh <registry/name:tag|registry/name@sha256:...>
#
# Modes (auto-selected):
#   keyless  COSIGN_KEY unset: OIDC identity from the CI provider (Sigstore Fulcio/Rekor)
#   keyed    COSIGN_KEY set (path, KMS URI like awskms://..., or env://VAR), optional COSIGN_PASSWORD
# Verification:
#   keyless  needs COSIGN_CERT_IDENTITY (or COSIGN_CERT_IDENTITY_REGEXP) and COSIGN_CERT_OIDC_ISSUER
#   keyed    needs COSIGN_PUBLIC_KEY (path, KMS URI)
set -euo pipefail

ref=${1:?usage: sign-image.sh <image-ref>}
COSIGN=${COSIGN:-cosign}
SKOPEO=${SKOPEO:-skopeo}

digest=$("$SKOPEO" inspect --format '{{.Digest}}' "docker://${ref}")
name=${ref%%@*}
last=${name##*/}
if [[ "$name" == */* ]]; then repo="${name%/*}/${last%%:*}"; else repo=${last%%:*}; fi
pinned="${repo}@${digest}"
echo "signing ${pinned}"

if [[ -n "${COSIGN_KEY:-}" ]]; then
    "$COSIGN" sign --yes --key "$COSIGN_KEY" "$pinned"
else
    "$COSIGN" sign --yes "$pinned"
fi

echo "verifying ${pinned}"
if [[ -n "${COSIGN_KEY:-}" ]]; then
    : "${COSIGN_PUBLIC_KEY:?set COSIGN_PUBLIC_KEY to verify a keyed signature}"
    "$COSIGN" verify --key "$COSIGN_PUBLIC_KEY" "$pinned" >/dev/null
else
    issuer=${COSIGN_CERT_OIDC_ISSUER:?set COSIGN_CERT_OIDC_ISSUER to verify a keyless signature}
    if [[ -n "${COSIGN_CERT_IDENTITY:-}" ]]; then
        "$COSIGN" verify --certificate-identity "$COSIGN_CERT_IDENTITY" --certificate-oidc-issuer "$issuer" "$pinned" >/dev/null
    else
        : "${COSIGN_CERT_IDENTITY_REGEXP:?set COSIGN_CERT_IDENTITY or COSIGN_CERT_IDENTITY_REGEXP}"
        "$COSIGN" verify --certificate-identity-regexp "$COSIGN_CERT_IDENTITY_REGEXP" --certificate-oidc-issuer "$issuer" "$pinned" >/dev/null
    fi
fi
echo "signature verified for ${pinned}"
