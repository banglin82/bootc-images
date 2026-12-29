# Signing and CI/CD

## Signing with cosign

`ci/sign-image.sh <image-ref>` resolves the registry digest with `skopeo`, signs
`<repo>@<digest>` and verifies the result.

- **Keyless (OIDC)**: run in CI with an OIDC identity (GitHub `id-token: write`, GitLab `id_tokens`).
  Verification needs `COSIGN_CERT_OIDC_ISSUER` and `COSIGN_CERT_IDENTITY` or `COSIGN_CERT_IDENTITY_REGEXP`.
- **Key based / KMS**: set `COSIGN_KEY` (file, `awskms://`, `gcpkms://`, `hashivault://`, `env://VAR`) and
  `COSIGN_PUBLIC_KEY` for verification. Keep private keys in the KMS or CI secret store, never in git
  (`*.key` and `*.pem` are gitignored).

```bash
make sign-base REGISTRY=ghcr.io/example TAG=1.0.0
```

## Enforcing signatures on hosts

The image ships `/etc/containers/policy.json` accepting any image (so local builds work) and
`/etc/containers/registries.d/default.yaml` with `use-sigstore-attachments: true`. For production,
replace the policy with a reject-by-default one and a `sigstoreSigned` requirement for your registry:

```json
{
  "default": [{"type": "reject"}],
  "transports": {
    "docker": {
      "registry.example.com/rocky10-bootc": [{
        "type": "sigstoreSigned",
        "fulcio": {
          "caPath": "/etc/pki/sigstore/fulcio_v1.crt.pem",
          "oidcIssuer": "https://token.actions.githubusercontent.com",
          "subjectEmail": "https://github.com/example/bootc-images/.github/workflows/build-sign.yml@refs/heads/main"
        },
        "rekorPublicKeyPath": "/etc/pki/sigstore/rekor.pub",
        "signedIdentity": {"type": "matchRepository"}
      }],
      "": [{"type": "reject"}]
    },
    "containers-storage": {"": [{"type": "insecureAcceptAnything"}]},
    "oci": {"": [{"type": "insecureAcceptAnything"}]}
  }
}
```

For key-based signatures use `{"type": "sigstoreSigned", "keyPath": "/etc/pki/containers/cosign.pub", "signedIdentity": {"type": "matchRepository"}}`.
Ship the final policy by editing `common/config/etc/containers/policy.json` so every host receives it
with the image, then `bootc switch` to the signed reference.

## Tetragon image and `policy.json`

The Tetragon Quadlet pulls `TETRAGON_IMAGE` (default `quay.io/cilium/tetragon:v1.8.0`) at first start. With a reject-by-default
`policy.json`, add a `docker` transport entry for that registry/repository (`sigstoreSigned` or, for an internal mirror, your own key),
otherwise the container will not start. Point `TETRAGON_IMAGE` at a signed internal mirror in locked-down environments.

## STIG scan reports and gating

`make scan` (or `make scan-<flavor>`) runs `scripts/scan-stig.sh`, which scans the built image with `stigctl` (profile `bootc-base`, `bootc-desktop` or `bootc-kiosk`) and writes to `$REPORTS_DIR` (default `reports/`):
`<flavor>-stigctl.json` (raw results), `<flavor>-junit.xml` (one test case per rule), `<flavor>-summary.json` (counts for pass/fail/exception/not_applicable/manual/skipped/error and failing V-IDs),
`<flavor>-packages.json` (RPM manifest) and, when the DISA XCCDF is present (`STIG_XCCDF_FILE` or `common/stig/source/U_RHEL_10_STIG_V1R3_Manual-xccdf.xml`), `<flavor>.cklb` for DISA STIG Viewer 3.
Set `STIG_MAX_FAILS=<n>` (or `STIG_STRICT=1` for 0; `OSCAP_*` names are accepted as aliases) to exit with status 2 when more rules fail; the gate runs after all files are written, so CI can still publish the JUnit report.

## STIG baseline comparison and approval gate

`scripts/compare-stig.py` compares the current scan summaries with an accepted baseline and reports **new** failing rules (JSON, Markdown and a
`stig-diff.env` file with `STIG_APPROVAL_REQUIRED`, `STIG_NEW_FINDINGS_COUNT`, `STIG_RESOLVED_FINDINGS_COUNT`, `STIG_NEW_FINDINGS_LIST`).

- `make compare-stig` compares `$(REPORTS_DIR)/` with `common/stig/baselines/` (override with `STIG_BASELINE_DIR`) and exits 3 on new findings.
- `make scan stig-baseline` snapshots the current scans into the baseline directory after a security review; commit the result.
- `ci/harness-pipeline.yaml` has three stages: `build_and_scan` (build, lint, scan, compare against the previous approved run in object storage with the
  git baselines as fallback, export reports, push **unsigned** candidates), a conditional `compliance_approval_gate` (a Harness Approval by
  `account.security_approvers`, only when `STIG_APPROVAL_REQUIRED` is `true`, with the approver's justification kept in the audit log), and
  `sign_and_promote_baseline` (cosign signing and promotion of the approved `*-summary.json` files to `openscap/baselines/latest/` (the bucket prefix keeps its historical name)).
  Hosts enforcing `sigstoreSigned` therefore cannot deploy anything that skipped the gate.
- GitHub Actions and GitLab run the comparison without failing the job and publish `stig-diff.md/json/env`; gate pushes with a GitHub Environment or a manual GitLab job if you need approval there.

## RPM package comparison and unified approval

`make scan` also exports an RPM manifest per flavor (`reports/<flavor>-packages.json`, `scripts/export-packages.sh`), the extra artifact next to the stigctl reports.
`scripts/compare-packages.py` diffs it against `common/packages/baselines/` (`PKG_BASELINE_DIR`) and reports added, removed and version-changed packages
(`pkg-diff.json/md/env`).

- `make compare-packages` exits 3 on changes; `make pkg-baseline` snapshots the current manifests.
- `make compare-changes` runs the STIG and package comparisons (both always print) and exits 3 if either needs approval; `make update-baselines` refreshes both baselines.
- In `ci/harness-pipeline.yaml` the `compare_changes` step produces `APPROVAL_REQUIRED` / `APPROVAL_REASONS` (plus the STIG and package details). The
  `compliance_approval_gate` stage runs when new STIG findings or package changes exist; it contains a commented `JiraCreate` step (connector, project key `SEC`, issue type `Change`)
  that you can enable to open a change ticket before the approval, and the approver can record a ticket id in the `jira_ticket` input. On approval, stage 3 signs the images and
  promotes both `*-summary.json` and `*-packages.json` to `openscap/baselines/latest/`.
- GitHub Actions and GitLab run both comparisons without failing and publish the diff reports.

## Build size options (`scripts/build.sh`)

Local builds keep layers for fast cached rebuilds. `CI_BUILD=1` targets small CI scratch disks and defaults `SQUASH_BASE=1`, `SQUASH_DERIVED=1`, `BUILD_LAYERS=0`, `PRUNE_BUILDERS=1`:
`--layers=false` (no intermediate or builder-stage layers), `--squash-all` for `base` (one clean layer), `--squash` for the other flavors (only the flavor's own changes
are squashed, parent layers stay shared), and `podman image prune -f` after each build. Each variable can be set individually. Measured for `CI_BUILD=1 make all`:
base 1 layer, derived flavors 2-4 layers, 12.1 GB for all seven images. Because layers are not cached, every CI build starts from scratch.

## CI pipelines

### Harness CI on self-hosted Kubernetes

`ci/harness-pipeline.yaml` builds on your own cluster (`infrastructure.type: KubernetesDirect`) instead of Harness Cloud:

- An in-cluster Harness Delegate backs the Kubernetes Cluster connector `k8s_cluster_connector`; `container_registry_connector` is a Docker Registry connector for `quay.io/podman/stable` (or your mirror).
- Namespace (`K8S_NAMESPACE`, default `harness-ci`): label it `pod-security.kubernetes.io/enforce: privileged`, because stage 1 runs Podman builds and stigctl scans in privileged containers. Stage 3 (signing, baseline promotion) is unprivileged and can run in a restricted namespace.
- Image size and scratch space: the pipeline builds with `CI_BUILD=1` (see above), which keeps the seven images at about 12 GB in total (7 unique layers) and peaks at roughly 25-35 GB while building; 40-50 GiB leaves headroom for kubelet eviction thresholds.
- Builder nodes: 4+ vCPU, 8+ GiB RAM and 40-50 GiB ephemeral storage for `/var/lib/containers` (an `EmptyDir` via `sharedPaths`; with small node disks mount a PVC at that path under `infrastructure.spec.volumes` instead and drop it from `sharedPaths`). Use `nodeSelector` and `tolerations` to target a dedicated builder pool. Every `Run` step carries explicit `resources.limits`.
- Object storage authentication: EKS IRSA through `serviceAccountName`, on-prem S3-compatible storage (MinIO/Ceph) with `AWS_ENDPOINT_URL`, `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` from Harness secrets (`S3Upload` also takes `endpointUrl`), or Artifactory/GCS using the commented alternatives.

- `ci/github-actions-build-sign.yml` (copy to `.github/workflows/`): builds the DAG, runs `make lint`,
  uploads the stigctl reports, pushes and signs.
- `ci/harness-pipeline.yaml`: Harness CI template (build, lint, scan with native JUnit report publishing, S3/Artifactory/GCS export of all reports, push and cosign sign).
- `ci/gitlab-ci.yml`: same stages with GitLab OIDC for keyless signing.
- Provide `ADMIN_PASSWORD_HASH` / `ADMIN_SSH_KEY_FILE` as CI secrets only if images are private.

## Roadmap

SBOM generation (`syft`) and attestation (`cosign attest`), scheduled rebuilds on upstream updates,
scanning booted VMs for authoritative STIG results.
