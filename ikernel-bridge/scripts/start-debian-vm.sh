#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BRIDGE_DIR="$ROOT_DIR/ikernel-bridge"
VM_DIR="$BRIDGE_DIR/linux-vm"
QEMU="$ROOT_DIR/third_party/qemu/build/qemu-system-aarch64"
PID_FILE="$ROOT_DIR/tmp/debian-vm.pid"
SERIAL_LOG="$ROOT_DIR/logs/debian-vm-serial.log"
QEMU_LOG="$ROOT_DIR/logs/debian-vm-qemu.log"
SHM_REGION="$ROOT_DIR/tmp/mactouch-gpu-region.bin"
SHM_SURFACE="$ROOT_DIR/tmp/mactouch-gpu-surface-ram.bin"
ROOTFS_IMG="$VM_DIR/mac-pro-root.img"

mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/tmp" "$VM_DIR"

if [[ ! -f "$ROOTFS_IMG" ]]; then
    dd if=/dev/zero of="$ROOTFS_IMG" bs=1m count=0 seek=32768 2>/dev/null
fi

if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    echo "[start-debian-vm] Already running (PID $(cat "$PID_FILE"))."
    exit 0
fi

# Decompress UEFI firmware once
if [[ ! -f "$VM_DIR/edk2-aarch64-code.fd" ]]; then
    bunzip2 -k -c "$ROOT_DIR/third_party/qemu/pc-bios/edk2-aarch64-code.fd.bz2" > "$VM_DIR/edk2-aarch64-code.fd"
fi
if [[ ! -f "$VM_DIR/edk2-aarch64-vars.fd" ]]; then
    bunzip2 -k -c "$ROOT_DIR/third_party/qemu/pc-bios/edk2-aarch64-vars.fd.bz2" > "$VM_DIR/edk2-aarch64-vars.fd"
fi

# Clone read-only Debian base image on first run
if [[ ! -f "$VM_DIR/debian-work.qcow2" ]]; then
    cp -c "$VM_DIR/debian-12-nocloud-arm64.qcow2" "$VM_DIR/debian-work.qcow2"
fi

# Ensure 1024 MiB region + 256 MiB surface RAM shared-memory files exist for dual nvdimm
if [[ ! -f "$SHM_REGION" ]]; then
    dd if=/dev/zero of="$SHM_REGION" bs=1m count=0 seek=1024 2>/dev/null
fi
if [[ ! -f "$SHM_SURFACE" ]]; then
    dd if=/dev/zero of="$SHM_SURFACE" bs=1m count=0 seek=256 2>/dev/null
fi

rm -f "$SERIAL_LOG" "$QEMU_LOG" "$ROOT_DIR/tmp/debian-serial.sock"

if [[ "${1:-}" == "--fg" ]]; then
    echo $$ > "$PID_FILE"
    exec "$QEMU" \
        -name "ikernel-debian-arm64" \
        -M "virt,nvdimm=on" \
        -accel hvf \
        -cpu host \
        -m "8G,slots=4,maxmem=12G" \
        -smp 6 \
        -display none \
        -monitor none \
        -L "$ROOT_DIR/third_party/qemu/pc-bios" \
        -drive "if=pflash,format=raw,readonly=on,file=$VM_DIR/edk2-aarch64-code.fd" \
        -drive "if=pflash,format=raw,file=$VM_DIR/edk2-aarch64-vars.fd" \
        -drive "if=virtio,format=qcow2,file=$VM_DIR/debian-work.qcow2" \
        -drive "if=virtio,format=raw,file=$ROOTFS_IMG" \
        -object "memory-backend-file,id=shm0,share=on,mem-path=$SHM_REGION,size=1024M" \
        -device "nvdimm,id=nvdimm0,memdev=shm0" \
        -object "memory-backend-file,id=shm1,share=on,mem-path=$SHM_SURFACE,size=256M" \
        -device "nvdimm,id=nvdimm1,memdev=shm1" \
        -fsdev "local,id=fsdev0,path=$BRIDGE_DIR,security_model=mapped-xattr" \
        -device "virtio-9p-pci,fsdev=fsdev0,mount_tag=hostbridge" \
        -device "virtio-serial-pci" \
        -chardev "socket,id=gpulink0,host=127.0.0.1,port=19500,reconnect-ms=500" \
        -device "virtserialport,chardev=gpulink0,name=dev.mactouch.gpulink" \
        -netdev "user,id=net0,hostfwd=tcp::2223-:22,hostfwd=tcp::27042-:27042" \
        -device "virtio-net-pci,netdev=net0" \
        -chardev "socket,id=ser0,path=$ROOT_DIR/tmp/debian-serial.sock,server=on,wait=off,logfile=$SERIAL_LOG" \
        -serial "chardev:ser0" \
        > "$QEMU_LOG" 2>&1
fi

nohup "$QEMU" \
    -name "ikernel-debian-arm64" \
    -M "virt,nvdimm=on" \
    -accel hvf \
    -cpu host \
    -m "8G,slots=4,maxmem=12G" \
    -smp 6 \
    -display none \
    -monitor none \
    -L "$ROOT_DIR/third_party/qemu/pc-bios" \
    -drive "if=pflash,format=raw,readonly=on,file=$VM_DIR/edk2-aarch64-code.fd" \
    -drive "if=pflash,format=raw,file=$VM_DIR/edk2-aarch64-vars.fd" \
    -drive "if=virtio,format=qcow2,file=$VM_DIR/debian-work.qcow2" \
    -drive "if=virtio,format=raw,file=$ROOTFS_IMG" \
    -object "memory-backend-file,id=shm0,share=on,mem-path=$SHM_REGION,size=1024M" \
    -device "nvdimm,id=nvdimm0,memdev=shm0" \
    -object "memory-backend-file,id=shm1,share=on,mem-path=$SHM_SURFACE,size=256M" \
    -device "nvdimm,id=nvdimm1,memdev=shm1" \
    -fsdev "local,id=fsdev0,path=$BRIDGE_DIR,security_model=mapped-xattr" \
    -device "virtio-9p-pci,fsdev=fsdev0,mount_tag=hostbridge" \
    -device "virtio-serial-pci" \
    -chardev "socket,id=gpulink0,host=127.0.0.1,port=19500,reconnect-ms=500" \
    -device "virtserialport,chardev=gpulink0,name=dev.mactouch.gpulink" \
    -netdev "user,id=net0,hostfwd=tcp::2223-:22,hostfwd=tcp::27042-:27042" \
    -device "virtio-net-pci,netdev=net0" \
    -chardev "socket,id=ser0,path=$ROOT_DIR/tmp/debian-serial.sock,server=on,wait=off,logfile=$SERIAL_LOG" \
    -serial "chardev:ser0" \
    < /dev/null > "$QEMU_LOG" 2>&1 &

PID=$!
echo "$PID" > "$PID_FILE"
echo "[start-debian-vm] Started Debian 12 ARM64 headless (PID $PID, SSH 127.0.0.1:2223, nvdimm 512M, 9p tag=hostbridge)"
