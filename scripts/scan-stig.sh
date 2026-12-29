#!/bin/bash
# STIG scan of a built image with stigctl: scripts/scan-stig.sh <flavor>
# Writes to $REPORTS_DIR (default reports/):
#   <flavor>-stigctl.json   raw stigctl results      <flavor>-junit.xml     JUnit XML (one test case per rule)
#   <flavor>-summary.json   normalised summary        <flavor>-packages.json RPM manifest
#   <flavor>.cklb           DISA STIG Viewer 3 checklist, only when the STIG XCCDF is available
# The XCCDF is taken from $STIG_XCCDF_FILE or common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml.
# CI gating: STIG_MAX_FAILS=<n> (alias OSCAP_MAX_FAILS) exits 2 when more than n rules fail; STIG_STRICT=1
# (alias OSCAP_STRICT=1) means 0. The gate runs after every artifact has been written.
set -euo pipefail

flavor=${1:?usage: scan-stig.sh <flavor>}
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REGISTRY=${REGISTRY:-localhost}
IMAGE_PREFIX=${IMAGE_PREFIX:-rocky10-bootc}
TAG=${TAG:-latest}
PODMAN=${PODMAN:-podman}
STIGCTL_BASELINE=${STIGCTL_BASELINE:-rhel10:v1r3}
image="${REGISTRY}/${IMAGE_PREFIX}-${flavor}:${TAG}"

case "$flavor" in
    base|server) profile=bootc-base ;;
    kiosk) profile=bootc-kiosk ;;
    desktop|desktop-nvidia|engineering|engineering-nvidia) profile=bootc-desktop ;;
    *) echo "unknown flavor: $flavor" >&2; exit 2 ;;
esac

REPORTS_DIR=${REPORTS_DIR:-${repo_root}/reports}
[[ $REPORTS_DIR == /* ]] || REPORTS_DIR="${repo_root}/${REPORTS_DIR}"
mkdir -p "$REPORTS_DIR"
out=$(cd "$REPORTS_DIR" && pwd)

xccdf=${STIG_XCCDF_FILE:-}
[[ -z $xccdf && -f ${repo_root}/common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml ]] \
    && xccdf=${repo_root}/common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml
mounts=(-v "${out}:/reports:z")
cklb_cmd=
if [[ -n $xccdf ]]; then
    mounts+=(-v "${xccdf}:/usr/share/stigctl/stig/rhel10/v1r3/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml:ro,z")
    cklb_cmd="stigctl --content-root /usr/share/stigctl scan ${STIGCTL_BASELINE} --profile ${profile} --hostname ${flavor} \\
        --format cklb --output /reports/${flavor}.cklb >>/reports/${flavor}-stdout.txt 2>&1 || true"
fi

# stigctl and the baseline, profiles and exceptions are baked into the image, exactly as on a booted host.
# Host keys are generated in the throwaway container so the sshd -T checks work.
"$PODMAN" run --rm --net=none --entrypoint /bin/bash "${mounts[@]}" "$image" -c "
    ssh-keygen -A >/dev/null 2>&1 || true
    stigctl --content-root /usr/share/stigctl scan ${STIGCTL_BASELINE} --profile ${profile} --hostname ${flavor} \\
        --format json --output /reports/${flavor}-stigctl.json --junit-output /reports/${flavor}-junit.xml \\
        >/reports/${flavor}-stdout.txt 2>&1
    rc=\$?
    ${cklb_cmd}
    exit \$rc"

python3 "${repo_root}/scripts/stigctl-to-summary.py" "${out}/${flavor}-stigctl.json" \
    --summary-json "${out}/${flavor}-summary.json" --flavor "$flavor" --image "$image" \
    --profile "$profile" --baseline "$STIGCTL_BASELINE"

REPORTS_DIR="$out" "${repo_root}/scripts/export-packages.sh" "${flavor}"

echo "== ${flavor} (${profile}): result counts"
python3 - "${out}/${flavor}-summary.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
print("  " + "  ".join(f"{k}={v}" for k, v in j["counts"].items()))
if j["failed_rules"]:
    print("  failing: " + ", ".join(r["id"] for r in j["failed_rules"]))
PY
echo "artifacts:"
echo "  stigctl: ${out}/${flavor}-stigctl.json"
echo "  junit:   ${out}/${flavor}-junit.xml"
echo "  summary: ${out}/${flavor}-summary.json"
echo "  packages: ${out}/${flavor}-packages.json"
[[ -f ${out}/${flavor}.cklb ]] && echo "  cklb:    ${out}/${flavor}.cklb"

max_fails=${STIG_MAX_FAILS:-${OSCAP_MAX_FAILS:-}}
[[ ${STIG_STRICT:-${OSCAP_STRICT:-}} == 1 ]] && max_fails=0
if [[ -n $max_fails ]]; then
    fail_count=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["counts"].get("fail", 0))' "${out}/${flavor}-summary.json")
    if (( fail_count > max_fails )); then
        echo "ERROR: ${flavor} has ${fail_count} STIG failures (max allowed: ${max_fails})" >&2
        exit 2
    fi
fi
