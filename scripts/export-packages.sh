#!/bin/bash
# Export sorted RPM package manifest from a built image: scripts/export-packages.sh <flavor>
# Writes $REPORTS_DIR/<flavor>-packages.json (default reports/<flavor>-packages.json).
set -euo pipefail

flavor=${1:?usage: export-packages.sh <flavor>}
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REGISTRY=${REGISTRY:-localhost}
IMAGE_PREFIX=${IMAGE_PREFIX:-rocky10-bootc}
TAG=${TAG:-latest}
PODMAN=${PODMAN:-podman}
image="${REGISTRY}/${IMAGE_PREFIX}-${flavor}:${TAG}"

REPORTS_DIR=${REPORTS_DIR:-${repo_root}/reports}
[[ $REPORTS_DIR == /* ]] || REPORTS_DIR="${repo_root}/${REPORTS_DIR}"
mkdir -p "$REPORTS_DIR"
out="${REPORTS_DIR}/${flavor}-packages.json"

"$PODMAN" run --rm --net=none --entrypoint /usr/bin/rpm "$image" \
    -qa --qf '%{NAME}\t%{EPOCHNUM}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\n' \
| python3 -c '
import json, sys
from pathlib import Path

flavor, image, out_path = sys.argv[1], sys.argv[2], Path(sys.argv[3])
pkgs = []
for raw in sys.stdin:
    line = raw.rstrip("\n")
    if not line:
        continue
    name, epoch, version, release, arch = line.split("\t")
    arch = "" if arch == "(none)" else arch
    evr = f"{version}-{release}" if epoch in ("", "0") else f"{epoch}:{version}-{release}"
    pkgs.append({
        "name": name,
        "epoch": epoch or "0",
        "version": version,
        "release": release,
        "arch": arch,
        "evr": evr,
    })

pkgs.sort(key=lambda p: (p["name"], p["arch"], p["epoch"], p["version"], p["release"]))
payload = {
    "flavor": flavor,
    "image": image,
    "package_count": len(pkgs),
    "packages": pkgs,
}
out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
print(f"exported {len(pkgs)} packages: {out_path}")
' "$flavor" "$image" "$out"
