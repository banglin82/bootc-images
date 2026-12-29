#!/bin/bash
# Launch a KVM test VM (UEFI + virtual TPM 2.0 + 120 GiB sparse qcow2 + VNC + SSH fwd)
# to test installing and running a built ISO.
# Usage: scripts/test-vm.sh <server|kiosk|desktop|desktop-nvidia|engineering|engineering-nvidia> [--reset] [--no-viewer] [--bg]
set -euo pipefail

flavor=${1:?usage: test-vm.sh <flavor> [--reset] [--no-viewer] [--bg]}
shift || true

reset=0
open_viewer=1
background=0
for arg in "$@"; do
    case "$arg" in
        --reset) reset=1 ;;
        --no-viewer) open_viewer=0 ;;
        --bg) background=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
iso="${VM_ISO:-$repo_root/output/${flavor}-iso/bootiso/install.iso}"
vm_dir="${VM_DIR:-$repo_root/output/vm-${flavor}}"
disk="$vm_dir/disk.qcow2"
ovmf_code=/usr/share/edk2/ovmf/OVMF_CODE.fd
ovmf_vars_src=/usr/share/OVMF/OVMF_VARS.fd
ovmf_vars="$vm_dir/OVMF_VARS.fd"
tpm_dir="$vm_dir/tpm"
tpm_sock="$tpm_dir/swtpm.sock"
mon_sock="$vm_dir/monitor.sock"
pid_file="$vm_dir/qemu.pid"
tpm_pid_file="$vm_dir/swtpm.pid"
log_file="$vm_dir/qemu.log"

VM_MEM=${VM_MEM:-8192}
VM_CPUS=${VM_CPUS:-4}
VM_DISK_SIZE=${VM_DISK_SIZE:-120G}
if [[ -z "${VM_SSH_PORT:-}" ]]; then
    VM_SSH_PORT=2222
    while python3 -c "import socket,sys; s=socket.socket(); sys.exit(0 if s.connect_ex(('127.0.0.1', ${VM_SSH_PORT})) == 0 else 1)" 2>/dev/null; do
        VM_SSH_PORT=$((VM_SSH_PORT + 1))
    done
fi
if [[ -z "${VM_VNC_DISPLAY:-}" ]]; then
    VM_VNC_DISPLAY=0
    while ss -tln 2>/dev/null | grep -qE "[:.] $((5900 + VM_VNC_DISPLAY))[[:space:]]|:((5900 + VM_VNC_DISPLAY))[[:space:]]" ||           python3 -c "import socket,sys; s=socket.socket(); sys.exit(0 if s.connect_ex(('127.0.0.1', 5900 + ${VM_VNC_DISPLAY})) == 0 else 1)" 2>/dev/null; do
        VM_VNC_DISPLAY=$((VM_VNC_DISPLAY + 1))
    done
fi
vnc_port=$((5900 + VM_VNC_DISPLAY))

qemu=$(command -v qemu-system-x86_64 2>/dev/null || echo /usr/libexec/qemu-kvm)
[[ -x "$qemu" ]] || { echo "ERROR: qemu-kvm not found" >&2; exit 1; }
[[ -f "$iso" ]] || { echo "ERROR: ISO not found: $iso (build with: make iso-${flavor})" >&2; exit 1; }
[[ -f "$ovmf_code" && -f "$ovmf_vars_src" ]] || { echo "ERROR: OVMF firmware not found" >&2; exit 1; }

if [[ -f "$pid_file" ]] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
    echo "VM for ${flavor} is already running (PID $(cat "$pid_file")), VNC 127.0.0.1:${vnc_port}, SSH 127.0.0.1:${VM_SSH_PORT}"
    exit 0
fi

if (( reset )); then
    rm -rf "$vm_dir"
fi

mkdir -p "$vm_dir" "$tpm_dir"
if [[ ! -f "$disk" ]]; then
    qemu-img create -f qcow2 "$disk" "$VM_DISK_SIZE" >/dev/null
    echo "Created sparse disk: $disk ($VM_DISK_SIZE)"
fi
if [[ ! -f "$ovmf_vars" ]]; then
    cp "$ovmf_vars_src" "$ovmf_vars"
fi

# Start virtual TPM 2.0 (swtpm) if installed
tpm_args=()
if command -v swtpm >/dev/null 2>&1; then
    if [[ -f "$tpm_pid_file" ]]; then
        kill "$(cat "$tpm_pid_file")" 2>/dev/null || true
    fi
    rm -f "$tpm_sock"
    swtpm socket --daemon --terminate --tpm2 \
        --tpmstate "dir=$tpm_dir" \
        --ctrl "type=unixio,path=$tpm_sock" \
        --pid "file=$tpm_pid_file" \
        --log "file=$tpm_dir/swtpm.log"
    tpm_args=(
        -chardev "socket,id=chrtpm,path=$tpm_sock"
        -tpmdev emulator,id=tpm0,chardev=chrtpm
        -device tpm-crb,tpmdev=tpm0
    )
fi

rm -f "$mon_sock"

# bootindex=1 on disk, bootindex=2 on ISO:
# - First boot (blank disk): UEFI falls through to ISO and runs the Anaconda installer.
# - After install + reboot: UEFI boots the installed disk automatically (no install loop).
qemu_cmd=(
    "$qemu"
    -name "rocky10-bootc-${flavor}"
    -enable-kvm
    -machine q35,accel=kvm
    -cpu host
    -smp "$VM_CPUS"
    -m "$VM_MEM"
    -drive "if=pflash,format=raw,readonly=on,file=$ovmf_code"
    -drive "if=pflash,format=raw,file=$ovmf_vars"
    -device virtio-scsi-pci,id=scsi0
    -drive "if=none,id=hd0,file=$disk,format=qcow2,discard=unmap"
    -device virtio-blk-pci,drive=hd0,bootindex=1
    -drive "if=none,id=cd0,file=$iso,media=cdrom,readonly=on"
    -device scsi-cd,bus=scsi0.0,drive=cd0,bootindex=2
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${VM_SSH_PORT}-:22"
    -device virtio-net-pci,netdev=net0
    -vga none
    -device virtio-gpu-pci,xres=1440,yres=900
    -device qemu-xhci
    -device usb-tablet
    -device usb-kbd
    -device virtio-rng-pci
    -vnc "127.0.0.1:${VM_VNC_DISPLAY}"
    -monitor "unix:$mon_sock,server,nowait"
    -serial "file:$vm_dir/serial.log"
    -pidfile "$pid_file"
    "${tpm_args[@]}"
)

echo "Starting VM: rocky10-bootc-${flavor}"
echo "  ISO:   $iso"
echo "  Disk:  $disk ($VM_DISK_SIZE)"
echo "  VNC:   vnc://127.0.0.1:${vnc_port}"
echo "  SSH:   ssh -p ${VM_SSH_PORT} aiadmin@127.0.0.1"
echo "  Login: aiadmin / Pa\$\$word123456 (default bootstrap credentials)"
echo "  LUKS:  ChangeMe-Initial-LUKS!  (default bootstrap passphrase)"
echo "  Stop:  kill \$(cat $pid_file)"

if (( background )); then
    nohup "${qemu_cmd[@]}" >"$log_file" 2>&1 </dev/null &
    sleep 1
    if ! kill -0 "$(cat "$pid_file" 2>/dev/null)" 2>/dev/null; then
        echo "ERROR: QEMU failed to start; log:" >&2
        cat "$log_file" >&2
        exit 1
    fi
    echo "  PID:   $(cat "$pid_file")"
    if (( open_viewer )) && command -v remote-viewer >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        nohup remote-viewer "vnc://127.0.0.1:${vnc_port}" >/dev/null 2>&1 </dev/null &
        echo "  Opened remote-viewer window."
    fi
else
    if (( open_viewer )) && command -v remote-viewer >/dev/null 2>&1 && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        (sleep 2 && remote-viewer "vnc://127.0.0.1:${vnc_port}" >/dev/null 2>&1) &
    fi
    exec "${qemu_cmd[@]}"
fi
