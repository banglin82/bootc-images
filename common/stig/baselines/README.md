# Accepted STIG scan baselines

`<flavor>-baseline.json` files record the stigctl rules (V-IDs) that fail in an offline scan of each flavor and have been reviewed and accepted
(mostly container-scan artifacts such as service, sysctl and SELinux-label checks, see `docs/stig-exceptions.md`).
`scripts/compare-stig.py` compares a new scan against them and flags **new** failing rules, which drive the CI approval gate.

- Compare: `make compare-stig` (needs a fresh `make scan`; exits 3 on new findings).
- Update after a security review: `make scan stig-baseline`, then commit the changed JSON files.
- CI can instead compare against the previous approved run's `*-summary.json` files exported to object storage
  (`ci/harness-pipeline.yaml` falls back to these git-tracked files when none exist yet).
- Flavors without a baseline file are reported as having no baseline; generate one with `make stig-baseline`.
