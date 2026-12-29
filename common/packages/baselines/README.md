# Accepted RPM package baselines

`<flavor>-packages-baseline.json` files record the sorted RPM manifest (name, epoch, version, release, arch) of each accepted flavor image.
`scripts/compare-packages.py` compares a new manifest (`reports/<flavor>-packages.json`, written by `scripts/export-packages.sh` during `make scan`)
and reports added, removed and version-changed packages, which drive the CI approval gate.

- Compare: `make compare-packages` (exits 3 on changes); `make compare-changes` checks STIG findings and packages together.
- Update after review: `make scan pkg-baseline` (or `make update-baselines` for STIG and packages), then commit the JSON files.
- CI can instead compare against the previous approved run's exported `*-packages.json` files in object storage
  (`ci/harness-pipeline.yaml` falls back to these git-tracked files when none exist yet).
- Expect legitimate changes on every rebuild (upstream updates, kernel, firmware); review them, then refresh the baseline.
