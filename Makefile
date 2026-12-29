REGISTRY          ?= localhost
IMAGE_PREFIX      ?= rocky10-bootc
TAG               ?= latest
BASE_IMAGE        ?= git.resf.org/sig_containers/rocky-bootc:10
PODMAN            ?= podman
DISK_TYPE         ?= qcow2
ADMIN_SSH_KEY_FILE   ?=
ADMIN_PASSWORD_HASH  ?=
NVIDIA_FLAVOR        ?= open
NVIDIA_VERSION       ?=
MOK_KEY_FILE         ?=
MOK_CERT_FILE        ?=
ELASTIC_AGENT_VERSION ?= 9.6.0
REPORTS_DIR          ?= reports
STIG_BASELINE_DIR    ?= common/stig/baselines
PKG_BASELINE_DIR     ?= common/packages/baselines
STIG_MAX_FAILS       ?=
STIG_STRICT          ?=
STIGCTL_VERSION      ?= 0.2.0
STIG_XCCDF_FILE      ?=
TETRAGON_IMAGE       ?= quay.io/cilium/tetragon:v1.8.0
PODMAN_DESKTOP_VERSION ?= 1.31.0
KUBECTL_MINOR        ?= v1.38
OPENBAO_VERSION      ?= 2.7.4
OPENTOFU_VERSION     ?= 1.13.12
FLUX_VERSION         ?= 2.10.2
KREW_VERSION         ?= 0.5.0
KUBELOGIN_VERSION    ?= 1.36.5
TALOSCTL_VERSION     ?= 1.14.8
OMNICTL_VERSION      ?= 1.15.1
SMALLSTEP_VERSION    ?= 0.73.1
SMALLSTEP_CHANNEL    ?= edge
LUKS_PASSPHRASE      ?=
LUKS_PASSPHRASE_FILE ?=
KIOSK_VDI_URL        ?= https://vdi.example.com
KIOSK_ALLOWED_DOMAINS ?=

FLAVORS := base server kiosk desktop desktop-nvidia engineering engineering-nvidia

export REGISTRY IMAGE_PREFIX TAG BASE_IMAGE PODMAN DISK_TYPE ADMIN_SSH_KEY_FILE ADMIN_PASSWORD_HASH KIOSK_VDI_URL KIOSK_ALLOWED_DOMAINS NVIDIA_FLAVOR NVIDIA_VERSION MOK_KEY_FILE MOK_CERT_FILE LUKS_PASSPHRASE LUKS_PASSPHRASE_FILE ELASTIC_AGENT_VERSION TETRAGON_IMAGE PODMAN_DESKTOP_VERSION KUBECTL_MINOR OPENBAO_VERSION OPENTOFU_VERSION FLUX_VERSION KREW_VERSION KUBELOGIN_VERSION TALOSCTL_VERSION OMNICTL_VERSION SMALLSTEP_VERSION SMALLSTEP_CHANNEL REPORTS_DIR STIG_MAX_FAILS STIG_STRICT STIGCTL_VERSION STIG_XCCDF_FILE STIG_BASELINE_DIR PKG_BASELINE_DIR

.DEFAULT_GOAL := help
.PHONY: help all $(FLAVORS) lint scan compare-stig stig-baseline pkg-manifest compare-packages pkg-baseline compare-changes update-baselines sign disk-server disk-workstation disk-kiosk disk-engineering disk-desktop-nvidia disk-engineering-nvidia clean

help: ## Show this help
	@awk 'BEGIN{FS=":.*## "} /^[a-zA-Z_%-]+:.*## /{printf "  %-18s %s\n",$$1,$$2}' $(MAKEFILE_LIST)

base: ## Build the hardened base image
	scripts/build.sh base

server: base ## Build the server image (from base)
	scripts/build.sh server

kiosk: base ## Build the VDI thin-client kiosk image (from base)
	scripts/build.sh kiosk

desktop: base ## Build the GNOME desktop image (from base)
	scripts/build.sh desktop

engineering: desktop ## Build the engineering image (from desktop)
	scripts/build.sh engineering

desktop-nvidia: desktop ## Build the desktop with NVIDIA drivers (NVIDIA_FLAVOR=open|proprietary, MOK_KEY_FILE/MOK_CERT_FILE)
	scripts/build.sh desktop-nvidia

engineering-nvidia: desktop-nvidia ## Build the engineering image with NVIDIA drivers
	scripts/build.sh engineering-nvidia

all: base server kiosk desktop desktop-nvidia engineering engineering-nvidia ## Build every image in DAG order

lint: $(addprefix lint-,$(FLAVORS)) ## Lint and compliance-check all images
lint-%: ## Lint one image (e.g. lint-base)
	scripts/lint.sh $*

scan: $(addprefix scan-,$(FLAVORS)) ## stigctl scan all flavors (raw JSON, JUnit XML, JSON summary, RPM manifest and optional CKLB in $(REPORTS_DIR)/)

scan-%: ## stigctl scan of one image; raw JSON, JUnit XML, JSON summary, RPM manifest and optional CKLB in $(REPORTS_DIR)/ (e.g. scan-base)
	scripts/scan-stig.sh $*

compare-stig: ## Compare current $(REPORTS_DIR)/ STIG scans against $(STIG_BASELINE_DIR)/ (exits 3 on new findings)
	python3 scripts/compare-stig.py --baseline-dir $(STIG_BASELINE_DIR) --current-dir $(REPORTS_DIR) \
		--json-out $(REPORTS_DIR)/stig-diff.json \
		--md-out $(REPORTS_DIR)/stig-diff.md \
		--env-out $(REPORTS_DIR)/stig-diff.env

stig-baseline: ## Snapshot current $(REPORTS_DIR)/ STIG scans into $(STIG_BASELINE_DIR)/
	python3 scripts/compare-stig.py --write-baseline --current-dir $(REPORTS_DIR) --baseline-dir $(STIG_BASELINE_DIR)

pkg-manifest: $(addprefix pkg-manifest-,$(FLAVORS)) ## Export RPM package manifests for all flavors to $(REPORTS_DIR)/

pkg-manifest-%: ## Export RPM package manifest for one flavor (e.g. pkg-manifest-base)
	scripts/export-packages.sh $*

compare-packages: ## Compare current $(REPORTS_DIR)/*-packages.json against $(PKG_BASELINE_DIR)/ (exits 3 on changes)
	python3 scripts/compare-packages.py --baseline-dir $(PKG_BASELINE_DIR) --current-dir $(REPORTS_DIR) \
		--json-out $(REPORTS_DIR)/pkg-diff.json \
		--md-out $(REPORTS_DIR)/pkg-diff.md \
		--env-out $(REPORTS_DIR)/pkg-diff.env

pkg-baseline: ## Snapshot current $(REPORTS_DIR)/*-packages.json into $(PKG_BASELINE_DIR)/
	python3 scripts/compare-packages.py --write-baseline --current-dir $(REPORTS_DIR) --baseline-dir $(PKG_BASELINE_DIR)

compare-changes: ## Compare both STIG findings and RPM packages against baselines (exits 3 if either requires approval)
	@rc=0; $(MAKE) --no-print-directory compare-stig || rc=3; $(MAKE) --no-print-directory compare-packages || rc=3; exit $$rc

update-baselines: stig-baseline pkg-baseline ## Snapshot both STIG and RPM package baselines from $(REPORTS_DIR)/

sign-%: ## Sign a pushed image with cosign (e.g. sign-base)
	ci/sign-image.sh $(REGISTRY)/$(IMAGE_PREFIX)-$*:$(TAG)

disk-server: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the server image
	scripts/build-disk.sh server $(DISK_TYPE)

disk-workstation: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the desktop image, for VM testing
	scripts/build-disk.sh desktop $(DISK_TYPE)

disk-kiosk: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the kiosk image
	scripts/build-disk.sh kiosk $(DISK_TYPE)

disk-engineering: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the engineering image
	scripts/build-disk.sh engineering $(DISK_TYPE)

disk-desktop-nvidia: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the desktop-nvidia image
	scripts/build-disk.sh desktop-nvidia $(DISK_TYPE)

disk-engineering-nvidia: ## Disk image (DISK_TYPE=qcow2|raw|iso) from the engineering-nvidia image
	scripts/build-disk.sh engineering-nvidia $(DISK_TYPE)

raw-%: ## Raw disk image for flashing (server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia), e.g. raw-kiosk
	scripts/build-disk.sh $* raw

iso-%: ## Bare-metal installer ISO, STIG LVM+LUKS2+FIPS; initial LUKS passphrase override: LUKS_PASSPHRASE[_FILE] (or =prompt)
	scripts/build-disk.sh $* iso

vm-%: ## Boot a KVM test VM (UEFI + TPM2 + VNC) from output/<flavor>-iso/bootiso/install.iso
	scripts/test-vm.sh $*

clean: ## Remove built images and generated output
	-for f in $(FLAVORS); do $(PODMAN) rmi -f $(REGISTRY)/$(IMAGE_PREFIX)-$$f:$(TAG); done
	rm -rf output reports
