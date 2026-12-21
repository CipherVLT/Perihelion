#!/usr/bin/env bash
# Check that a Bluetooth or USB headset has everything it needs on an
# installed Perihelion, before building an ISO. Perihelion installs with weak
# dependencies off, so anything Fedora only "recommends" is NOT there unless a
# package list names it. This resolves what really gets installed and fails
# with the exact missing piece:
#
#   - PipeWire, WirePlumber, the PulseAudio compatibility layer, BlueZ and
#     pactl are listed (packages/*.txt)
#   - PipeWire's Bluetooth plugin (libspa-bluez5) comes with a package we install
#   - rtkit (realtime audio threads) comes with PipeWire, or is listed
#   - every kernel module a headset needs sits in a kernel package that is
#     installed: Bluetooth core and USB adapters (bluetooth, btusb, chip
#     helpers), RFCOMM (the headset/microphone profile, HFP/HSP), and USB
#     audio (snd-usb-audio: Logitech LIGHTSPEED receivers, USB DACs, wired
#     headsets)
#   - Fedora's default preset starts PipeWire, its Pulse server and
#     WirePlumber in every user session without anyone enabling them
#
# Run on Fedora (or in a fedora:45 container), like check-packages.sh:
#   podman run --rm -v "$PWD":/src:Z -w /src registry.fedoraproject.org/fedora:45 \
#       scripts/check-audio-stack.sh
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flavor=${1:-mango}
bad=0
fail() { printf '  FAIL  %s\n' "$*"; bad=1; }
ok() { printf '  ok    %s\n' "$*"; }

# Packages the flavor installs by name (packages/*.txt, groups skipped).
lists=$(sed -n 's/^# PACKAGES:[[:space:]]*//p' "${repo_dir}/kickstart/flavors/${flavor}.ks")
listed=$(for l in ${lists}; do
    sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' -e '/^@/d' "${repo_dir}/packages/${l}.txt"
done | sed -e 's/\.\(x86_64\|i686\|noarch\)$//' | sort -u)
is_listed() { grep -qx "$1" <<<"${listed}"; }

# Name of every package a plain install of $1 pulls in with weak deps off,
# one hop (what its Requires: resolve to).
hard_deps() {
    dnf5 repoquery -q --latest-limit=1 --providers-of=requires --qf '%{name}\n' "$1" 2>/dev/null | sort -u
}
# Packages that own a file matching the glob $1.
owners() {
    dnf5 repoquery -q --latest-limit=1 --file "$1" --qf '%{name}\n' 2>/dev/null | sort -u
}
# Is package $1 installed by this flavor: listed, or required by the kernel
# meta package / pipewire / wireplumber (the hard dependencies).
installed_set="$(printf '%s\n' "${listed}"; for p in kernel pipewire wireplumber bluez; do hard_deps "${p}"; done)"
installed_set="$(sort -u <<<"${installed_set}")"
is_installed() { grep -qx "$1" <<<"${installed_set}"; }

echo "== listed packages"
for p in pipewire pipewire-alsa pipewire-pulseaudio wireplumber bluez pulseaudio-utils; do
    if is_listed "${p}"; then ok "${p} is in a package list"; else fail "${p} is not in any package list of ${flavor}"; fi
done

echo "== PipeWire Bluetooth plugin"
plugin=$(owners '/usr/lib64/spa-0.2/bluez5/libspa-bluez5.so')
if [[ -z "${plugin}" ]]; then
    fail "no Fedora package ships /usr/lib64/spa-0.2/bluez5/libspa-bluez5.so"
else
    for p in ${plugin}; do
        if is_installed "${p}"; then ok "libspa-bluez5.so comes with ${p}, which is installed"; else fail "libspa-bluez5.so is in ${p}, which this install does not pull in (add it to packages/base.txt)"; fi
    done
fi

echo "== rtkit"
if is_installed rtkit; then ok "rtkit is installed"; else fail "rtkit is not installed (PipeWire asks it for realtime audio threads)"; fi

echo "== kernel modules a headset needs"
kernel_pkgs="$(hard_deps kernel | grep '^kernel' || true)"
echo "  kernel meta package pulls in: $(tr '\n' ' ' <<<"${kernel_pkgs}")"
# Required: without these a headset cannot work at all. Optional: chip
# helpers a given adapter may or may not need (some are built in).
for mod in bluetooth btusb rfcomm snd-usb-audio btrtl btintel btbcm btmtk bnep; do
    # The regular kernel only: the debug kernel's copy is not ours.
    own=$(owners "*/${mod}.ko*" | grep '^kernel' | grep -v -e '-debug' -e '-rt' || true)
    if [[ -z "${own}" ]]; then
        case "${mod}" in
            bluetooth | btusb | rfcomm | snd-usb-audio) fail "${mod}: no kernel package ships ${mod}.ko (the lookup came back empty)" ;;
            *) printf '  info  %s: no separate module file in Fedora (built in, or renamed)\n' "${mod}" ;;
        esac
        continue
    fi
    got=""
    for p in ${own}; do is_installed "${p}" && got=${p}; done
    if [[ -n "${got}" ]]; then ok "${mod} is in ${got}, installed"; else fail "${mod} is in ${own//$'\n'/ }, which this install does not pull in (add it to packages/base.txt)"; fi
done

echo "== default user services"
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
preset_pkgs=$(owners '/usr/lib/systemd/user-preset/*.preset')
if [[ -z "${preset_pkgs}" ]]; then
    fail "no package ships a systemd user preset"
else
    command -v rpm2cpio >/dev/null && command -v cpio >/dev/null || dnf5 install -y --setopt=install_weak_deps=False cpio >/dev/null
    for p in ${preset_pkgs}; do
        dnf5 download -q --destdir "${work}" "${p}" >/dev/null 2>&1 || true
    done
    ( cd "${work}" && for r in ./*.rpm; do [[ -e "${r}" ]] && rpm2cpio "${r}" | cpio -idm --quiet 2>/dev/null; done ) || true
    presets=$(cat "${work}"/usr/lib/systemd/user-preset/*.preset 2>/dev/null || true)
    for unit in pipewire.socket pipewire-pulse.socket wireplumber.service; do
        if grep -Eq "^enable[[:space:]]+(${unit}|${unit%%.*}\\.\\*|\\*)" <<<"${presets}"; then
            ok "user preset enables ${unit}"
        else
            fail "no user preset enables ${unit}: enable it for all users in %post (systemctl --global enable ${unit})"
        fi
    done
fi

(( bad == 0 )) || { echo "audio stack check: FAILED"; exit 1; }
echo "audio stack check: passed"
