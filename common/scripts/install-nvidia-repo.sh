#!/bin/bash
# Install the NVIDIA CUDA repository with a fingerprint-pinned GPG key.
set -euo pipefail

NVIDIA_DIR=${NVIDIA_DIR:-/run/build-nvidia}
KEY_URL=https://developer.download.nvidia.com/compute/cuda/repos/rhel10/x86_64/CDF6BA43.pub
KEY_FPR=327FC5D76A76DC2099AEF71F7ABC4241CDF6BA43
key=/etc/pki/rpm-gpg/RPM-GPG-KEY-nvidia-cuda

curl --fail --silent --show-error --location --proto '=https' -o "$key" "$KEY_URL"
gpg --show-keys --with-colons "$key" | grep -q "^fpr:::::::::${KEY_FPR}:" \
    || { echo "ERROR: NVIDIA GPG key fingerprint mismatch" >&2; rm -f "$key"; exit 1; }
chmod 0644 "$key"
rpm --import "$key"
install -m 0644 "$NVIDIA_DIR/etc/yum.repos.d/cuda-rhel10.repo" /etc/yum.repos.d/cuda-rhel10.repo
