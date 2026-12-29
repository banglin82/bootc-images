#!/bin/bash
# Install kubectl from the official Kubernetes RPM repository with a fingerprint-pinned GPG key.
# Env: KUBECTL_MINOR (default v1.38)
set -euo pipefail

minor=${KUBECTL_MINOR:-v1.38}
base=https://pkgs.k8s.io/core:/stable:/${minor}/rpm
key_fpr=DE15B14486CD377B9E876E1A234654DA9A296436
key=/etc/pki/rpm-gpg/RPM-GPG-KEY-kubernetes

curl --fail --silent --show-error --location --proto '=https' -o "$key" "$base/repodata/repomd.xml.key"
gpg --show-keys --with-colons "$key" | grep -q "^fpr:::::::::${key_fpr}:" \
    || { echo "ERROR: Kubernetes GPG key fingerprint mismatch" >&2; rm -f "$key"; exit 1; }
chmod 0644 "$key"
rpm --import "$key"

cat > /etc/yum.repos.d/kubernetes.repo <<REPO
[kubernetes]
name=Kubernetes ${minor}
baseurl=${base}/
enabled=1
gpgcheck=1
repo_gpgcheck=0
gpgkey=file://${key}
exclude=kubelet kubeadm cri-tools kubernetes-cni
REPO

dnf -y install kubectl
kubectl completion bash > /usr/share/bash-completion/completions/kubectl
chmod 0644 /usr/share/bash-completion/completions/kubectl
dnf clean all
rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log /var/lib/dnf/history*
