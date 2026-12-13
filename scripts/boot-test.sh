#!/usr/bin/env bash
# End-to-end boot test: install a boottest ISO (scripts/build-iso.sh with
# PERIHELION_KS_TEST=1) into a fresh virtual disk with QEMU, boot the
# installed system, and read its report from the serial port. Fails unless
# the installed system reaches the SDDM login screen on its own.
#
# This is the one check that boots the real result: the install rehearsal
# (scripts/test-install.sh) runs the %post scripts in a container, which
# can't show that a display manager starts.
#
# Usage: scripts/boot-test.sh ISO [WORKDIR]
# Needs: qemu-system-x86_64 and qemu-img, /dev/kvm (GitHub's ubuntu runners
# have it), network for the installer's package downloads.
set -euo pipefail

iso=${1:?usage: $0 ISO [WORKDIR]}
work=${2:-out/boot-test}
[[ "$(basename "${iso}")" == *boottest* ]] || { echo "refusing: ${iso} is not a boottest ISO" >&2; exit 1; }
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo "no usable /dev/kvm" >&2; exit 1; }
mkdir -p "${work}"
disk="${work}/disk.qcow2"
rm -f "${disk}"
qemu-img create -q -f qcow2 "${disk}" 40G

qemu=(qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 6144
      -machine q35 -device virtio-vga -display none
      -nic user,model=virtio-net-pci
      -drive "file=${disk},if=virtio,format=qcow2")

echo "::group::Install (unattended; the VM powers off when Anaconda is done)"
start=${SECONDS}
timeout --foreground 160m "${qemu[@]}" -cdrom "${iso}" -boot once=d \
    -serial "file:${work}/install-serial.log" || { echo "installer VM timed out or failed" >&2; tail -n 80 "${work}/install-serial.log" >&2; exit 1; }
echo "install took $(( (SECONDS - start) / 60 )) min"
tail -n 40 "${work}/install-serial.log"
echo "::endgroup::"

echo "::group::First boots (SELinux relabel + reboot, then the login screen)"
start=${SECONDS}
timeout --foreground 30m "${qemu[@]}" -boot c -serial "file:${work}/boot-serial.log" || true
echo "boot took $(( (SECONDS - start) / 60 )) min"
grep -a 'PERIHELION-BOOTTEST' "${work}/boot-serial.log" || { echo "no report on the serial port" >&2; tail -n 120 "${work}/boot-serial.log" >&2; }
echo "::endgroup::"

grep -aq 'PERIHELION-BOOTTEST: SESSION: PASS' "${work}/boot-serial.log" ||
    echo "::warning::the Perihelion session did not start in the VM (no 3D in QEMU can cause this; the login screen is what this test decides on)"
if grep -aq 'PERIHELION-BOOTTEST: RESULT: PASS' "${work}/boot-serial.log"; then
    echo "boot test: the installed system reached the login screen"
else
    echo "::error::boot test: the installed system did NOT reach the login screen"
    exit 1
fi
