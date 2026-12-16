#!/usr/bin/env bash
# End-to-end boot tests of a boottest ISO (scripts/build-iso.sh with
# PERIHELION_KS_TEST set), in QEMU/KVM.
#
# FIRMWARE=uefi (default): OVMF, with the ISO attached as a USB stick, the way
#   a dd-written stick is booted. The firmware reads the FAT EFI partition's
#   grub.cfg there, not the one inside the ISO file system, so this is the
#   path that decides what a real stick boots. The boot menu is not touched:
#   the default entry starts after the menu's timeout.
# FIRMWARE=bios: SeaBIOS with the ISO as a CD.
#
# MODE=install (default): the ISO's kickstart is the unattended test one
#   (PERIHELION_KS_TEST=1). Install onto a blank disk, boot the result, read
#   its report from the serial port; fail unless the installed system reaches
#   the SDDM login screen. An installer that stops to ask what to install, or
#   that ignores the kickstart, never finishes and fails the test. The
#   installer's console is also searched for the software selection screen.
# MODE=screen: the ISO's kickstart is the screen one (PERIHELION_KS_TEST=screen).
#   Boot the graphical installer to its Installation Summary, take screenshots,
#   read them with OCR. Fails if the software selection screen (Base
#   Environment, Workstation, KDE...) is on the screen. With
#   EXPECT_SOFTWARE_SPOKE=1 it is the negative control: the ISO leaves that
#   screen visible and the test fails unless it is seen, proving the check works.
#
# Usage: [FIRMWARE=uefi|bios] [MODE=install|screen] scripts/boot-test.sh ISO [WORKDIR]
# Needs: qemu-system-x86_64, qemu-img, /dev/kvm, OVMF (uefi), tesseract and
# ImageMagick (screen mode), network for the installer's package downloads.
set -euo pipefail

iso=${1:?usage: $0 ISO [WORKDIR]}
work=${2:-out/boot-test}
firmware=${FIRMWARE:-uefi}
mode=${MODE:-install}
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ "$(basename "${iso}")" == *boottest* ]] || { echo "refusing: ${iso} is not a boottest ISO" >&2; exit 1; }
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo "no usable /dev/kvm" >&2; exit 1; }
mkdir -p "${work}"
disk="${work}/disk.qcow2"
rm -f "${disk}"
qemu-img create -q -f qcow2 "${disk}" 40G

common=(qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 6144 -machine q35
        -device virtio-vga -display none -nic user,model=virtio-net-pci)
fw=()
if [[ "${firmware}" == uefi ]]; then
    code='' vars=''
    for f in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd; do [[ -z "${code}" && -f "${f}" ]] && code=${f}; done
    for f in /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd; do [[ -z "${vars}" && -f "${f}" ]] && vars=${f}; done
    [[ -n "${code}" && -n "${vars}" ]] || { echo "OVMF firmware not found (apt install ovmf)" >&2; exit 1; }
    cp "${vars}" "${work}/OVMF_VARS.fd"
    fw=(-drive "if=pflash,format=raw,unit=0,readonly=on,file=${code}"
        -drive "if=pflash,format=raw,unit=1,file=${work}/OVMF_VARS.fd")
fi
hdd=(-drive "if=none,id=hd,file=${disk},format=qcow2" -device "virtio-blk-pci,drive=hd,bootindex=2")
if [[ "${firmware}" == uefi ]]; then
    # The ISO as a USB stick, first in the boot order.
    media=(-device qemu-xhci,id=xhci -drive "if=none,id=stick,format=raw,readonly=on,file=${iso}"
           -device usb-storage,bus=xhci.0,drive=stick,bootindex=1)
else
    media=(-cdrom "${iso}")
fi

# --- screen mode ----------------------------------------------------------
if [[ "${mode}" == screen ]]; then
    qmp="${work}/qmp.sock"
    rm -f "${qmp}"
    "${common[@]}" "${fw[@]}" "${hdd[@]}" "${media[@]}" -qmp "unix:${qmp},server,nowait" \
        -serial "file:${work}/screen-serial.log" &
    vm=$!
    trap 'kill ${vm} 2>/dev/null || true' EXIT
    for _ in $(seq 1 30); do [[ -S "${qmp}" ]] && break; sleep 1; done
    echo "::group::Screens (every 20 s, read with OCR)"
    verdict=""
    seen_menu=0
    start=${SECONDS}
    n=0
    while (( SECONDS - start < 1500 )); do
        kill -0 ${vm} 2>/dev/null || { echo "the VM exited early" >&2; break; }
        n=$((n + 1))
        shot="${work}/screen-$(printf %03d ${n}).png"
        python3 -I "${here}/boot-test.py" shot "${qmp}" "${shot}" 2>/dev/null || { sleep 5; continue; }
        text=$(python3 -I "${here}/boot-test.py" ocr "${shot}" 2>/dev/null || true)
        upper=$(tr '[:lower:]' '[:upper:]' <<<"${text}")
        echo "--- t=$((SECONDS - start))s screen ${n}: $(tr '\n' ' ' <<<"${text}" | cut -c1-300)"
        if grep -q 'INSTALL PERIHELION' <<<"${upper}"; then seen_menu=1; fi
        if grep -qE 'INSTALL FEDORA|TROUBLESHOOTING|RESCUE A FEDORA' <<<"${upper}"; then
            verdict="FAIL: a stock Fedora boot menu is on the screen"; break
        fi
        # The hub is up when its destination spoke is there. A last look a
        # little later lets every spoke finish drawing.
        if grep -qE 'INSTALLATION DESTINATION|INSTALLATION SUMMARY' <<<"${upper}"; then
            sleep 20
            python3 -I "${here}/boot-test.py" shot "${qmp}" "${shot}" 2>/dev/null || true
            text=$(python3 -I "${here}/boot-test.py" ocr "${shot}" 2>/dev/null || true)
            upper=$(tr '[:lower:]' '[:upper:]' <<<"${text}")
            echo "=== Installation Summary reached; the screen reads:"
            echo "${text}"
            if grep -qE 'SOFTWARE SELECTION|BASE ENVIRONMENT|WORKSTATION|KDE PLASMA' <<<"${upper}"; then
                verdict="SOFTWARE"
            else
                verdict="HUB"
            fi
            break
        fi
        sleep 20
    done
    echo "::endgroup::"
    kill ${vm} 2>/dev/null || true
    wait ${vm} 2>/dev/null || true
    trap - EXIT
    echo "boot menu 'Install Perihelion' seen by OCR: ${seen_menu} (the menu files are also checked statically)"
    case "${verdict}:${EXPECT_SOFTWARE_SPOKE:-0}" in
        HUB:0) echo "screen test: Anaconda reached the Installation Summary and there is no software selection screen" ;;
        SOFTWARE:1) echo "screen test (negative control): the software selection screen WAS detected, so the check can see it" ;;
        HUB:1) echo "::error::negative control failed: the screen was left visible but not detected; the check proves nothing"; exit 1 ;;
        SOFTWARE:0) echo "::error::the software selection screen (environment choice) is on the installer's screen"; exit 1 ;;
        *) echo "::error::screen test: Anaconda never reached the Installation Summary (${verdict:-no verdict})"; tail -n 30 "${work}/screen-serial.log" >&2 || true; exit 1 ;;
    esac
    exit 0
fi

# --- install mode -----------------------------------------------------------
echo "::group::Install (${firmware}, unattended; the VM powers off when Anaconda is done)"
start=${SECONDS}
timeout --foreground 160m "${common[@]}" "${fw[@]}" "${hdd[@]}" "${media[@]}" \
    $([[ ${firmware} == bios ]] && echo -boot once=d) \
    -serial "file:${work}/install-serial.log" || { echo "installer VM timed out or failed" >&2; tail -n 80 "${work}/install-serial.log" >&2; exit 1; }
echo "install took $(( (SECONDS - start) / 60 )) min"
tail -n 40 "${work}/install-serial.log"
echo "::endgroup::"
# The installer worked from the kickstart: it never showed a software choice.
if grep -aiE 'Base Environment|Software selection|Please make your choice' "${work}/install-serial.log" >/dev/null; then
    echo "::error::the installer's console shows a software selection prompt:"
    grep -aiE 'Base Environment|Software selection|Please make your choice' "${work}/install-serial.log" | head -n 5
    exit 1
fi
grep -aq 'Perihelion' "${work}/install-serial.log" || echo "::notice::no 'Perihelion' on the installer console"
if grep -aqE '\[perihelion\] (ERROR|%post FAILED|WARN)|kickstart script|ks-script' "${work}/install-serial.log"; then
    echo "::group::Errors from Perihelion's %post on the installer console"
    grep -aE '\[perihelion\]|kickstart script|ks-script|Traceback|Problem|resolve|nothing provides|conflict|requires|Curl|Cannot|No match|[Ee]rror|Failed to|Status code|mirror|GPG|signature|Transaction' "${work}/install-serial.log" |
        grep -avE '^\[ *[0-9.]+\] (audit|systemd)|OK  \]' | tr -d '\r' | tail -n 80
    echo "::endgroup::"
fi
# Perihelion's %post failed: the installer stops there and powers off as if
# it had finished, leaving a half-configured system. Fail now, not after a
# 30-minute boot that cannot reach the login screen.
if grep -aq '\[perihelion\] %post FAILED' "${work}/install-serial.log"; then
    echo "::error::boot test (${firmware}): Perihelion's %post failed in the installer (lines above)"
    exit 1
fi
if grep -aq 'PERIHELION-INSTALL:' "${work}/install-serial.log"; then
    echo "::group::What the installer left on the disk (test ISO's report)"
    grep -a 'PERIHELION-INSTALL:' "${work}/install-serial.log" | tr -d '\r'
    echo "::endgroup::"
fi

echo "::group::First boots (${firmware}: SELinux relabel + reboot, then the login screen)"
start=${SECONDS}
rc=0
# The stick is out: boot from the installed disk (same firmware variables).
timeout --foreground 30m "${common[@]}" "${fw[@]}" "${hdd[@]}" -boot c -serial "file:${work}/boot-serial.log" \
    -serial "file:${work}/report.log" || rc=$?
echo "boot took $(( (SECONDS - start) / 60 )) min (qemu exit ${rc})"
echo "::endgroup::"
# Audit lines (SELinux denials, unit start/stop records) can fill the whole
# tail and hide where the boot stopped: the console without them, then a
# count of the denials by process, permission and file label.
sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\x1b\][^\\]*\\//g' "${work}/boot-serial.log" | tr -d '\r' | grep -av '^$' > "${work}/boot-console.log" || true
echo "::group::Console of the installed system (last 250 lines, audit records left out)"
grep -avE 'audit: type=|audit\([0-9.:]+\)|kauditd_printk_skb' "${work}/boot-console.log" | tail -n 250
echo "::endgroup::"
if grep -aq 'PERIHELION-STALL:' "${work}/boot-console.log"; then
    echo "::group::Why the boot stalled (test ISO's report at 150 s)"
    grep -a 'PERIHELION-STALL:' "${work}/boot-console.log" | sed 's/^.*\(PERIHELION-\)/\1/'
    echo "::endgroup::"
fi
if grep -aq 'avc:  denied' "${work}/boot-console.log"; then
    echo "::group::SELinux denials on the installed system (count, process, permission, path, label, enforcing)"
    grep -ao 'avc:  denied.*' "${work}/boot-console.log" |
        sed -E 's/.*denied +\{ ([^}]*)\}.*comm="([^"]*)".*/\2 {\1}&/; s/^([^{]*\{[^}]*\}).*(path|name)="([^"]*)".*tcontext=([^ ]*).*permissive=([01]).*/\1 \3 \4 permissive=\5/' |
        sort | uniq -c | sort -rn | head -n 30
    echo "::endgroup::"
fi
echo "Report (second serial port):"
cat "${work}/report.log" 2>/dev/null || echo "  (empty)"

grep -aq 'PERIHELION-BOOTTEST: SESSION: PASS' "${work}/report.log" ||
    echo "::warning::the Perihelion session did not start in the VM (no 3D in QEMU can cause this; the login screen is what this test decides on)"
if grep -aq 'PERIHELION-BOOTTEST: RESULT: PASS' "${work}/report.log"; then
    echo "boot test (${firmware}): the installed system reached the login screen"
else
    echo "::error::boot test (${firmware}): the installed system did NOT reach the login screen"
    exit 1
fi
