#!/usr/bin/env bash
# Check that a built ISO can only install Perihelion. build-iso.sh runs this
# on every ISO before it is allowed to exist, and CI runs it again on the file
# that gets published.
#
#   - the media is Fedora Server's (volume label Fedora-S-dvd-x86_64-<n>)
#   - all three boot menus (UEFI file system, BIOS, and the FAT EFI partition
#     a USB stick boots from) are Perihelion-only: scripts/patch-grub.py check
#   - /perihelion.ks is the complete kickstart: a full %packages section, no
#     environment (@^...), no disk-erasing commands (release mode)
#   - /images/product.img hides the software selection screen
#   - the media checksum is intact
#
# Usage: scripts/verify-iso.sh ISO [release|test]
#   test: for CI's boottest ISOs; their kickstarts may erase the disk, and the
#         software selection screen may be visible (the negative control).
set -euo pipefail

iso=${1:?usage: $0 ISO [release|test]}
mode=${2:-release}
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
fail=0
bad() { printf 'verify-iso: FAIL: %s\n' "$*" >&2; fail=1; }
ok() { printf 'verify-iso: ok: %s\n' "$*"; }
extract() { # path out
    rm -f "$2"
    xorriso -osirrox on -indev "${iso}" -extract "$1" "$2" >/dev/null 2>&1 && [[ -s "$2" ]]
}

volume=$(dd if="${iso}" bs=1 skip=$((16 * 2048 + 40)) count=32 status=none | tr -d '\0' | sed 's/ *$//')
if [[ "${volume}" =~ ^Fedora-S-dvd-x86_64-[0-9]+$ ]]; then ok "Fedora Server media (${volume})"; else bad "volume label is '${volume}', not Fedora Server media"; fi

# The three boot menus.
for cfg in /EFI/BOOT/grub.cfg /boot/grub2/grub.cfg; do
    if extract "${cfg}" "${work}/menu"; then
        if "${repo_dir}/scripts/patch-grub.py" check "${work}/menu"; then ok "boot menu ${cfg} is Perihelion only"; else bad "boot menu ${cfg}"; fi
    else
        bad "cannot read ${cfg}"
    fi
done
xorriso -osirrox on -indev "${iso}" -extract_boot_images "${work}/boot" >/dev/null 2>&1 || true
esp="${work}/boot/gpt_part2_efi.img"
if [[ -s "${esp}" && -s "${work}/boot/eltorito_img2_uefi.img" ]] && cmp -s "${esp}" "${work}/boot/eltorito_img2_uefi.img"; then
    if mcopy -i "${esp}" ::/EFI/BOOT/grub.cfg "${work}/esp-menu" &&
        "${repo_dir}/scripts/patch-grub.py" check "${work}/esp-menu"; then
        ok "the FAT EFI partition's boot menu (what a USB stick boots) is Perihelion only"
    else
        bad "the FAT EFI partition's /EFI/BOOT/grub.cfg"
    fi
else
    bad "no matching GPT partition 2 / El Torito EFI image"
fi

# The kickstart.
if extract /perihelion.ks "${work}/ks"; then
    packages=$(sed -n '/^%packages/,/^%end$/p' "${work}/ks" | grep -cv -e '^%' -e '^#' || true)
    if (( packages >= 50 )); then ok "kickstart %packages lists ${packages} packages"; else bad "kickstart %packages lists only ${packages} packages"; fi
    if grep -q '^@\^' "${work}/ks"; then bad "kickstart picks an environment (@^...)"; else ok "kickstart picks no environment"; fi
    grep -qx 'xconfig --startxonboot' "${work}/ks" && ok "kickstart boots to the login screen" || bad "kickstart lacks xconfig --startxonboot"
    if [[ "${mode}" == release ]]; then
        if grep -qE '^(zerombr|clearpart|autopart|cmdline|graphical|text)\b' "${work}/ks"; then
            bad "release ISO carries a test kickstart (unattended or disk-erasing)"
        else
            ok "no test commands in the kickstart"
        fi
    fi
else
    bad "no /perihelion.ks on the ISO"
fi

# product.img: the installer configuration.
if extract /images/product.img "${work}/product.img"; then
    if rdsquashfs -c etc/anaconda/conf.d/90-perihelion.conf "${work}/product.img" > "${work}/conf" 2>/dev/null; then
        if grep -q 'SoftwareSelectionSpoke' "${work}/conf"; then
            ok "software selection screen is hidden"
        elif [[ "${mode}" == test ]]; then
            ok "TEST ISO: software selection screen left visible (negative control)"
        else
            bad "product.img does not hide the software selection screen"
        fi
    else
        bad "product.img has no etc/anaconda/conf.d/90-perihelion.conf"
    fi
else
    bad "no /images/product.img on the ISO"
fi

checkisomd5 "${iso}" >/dev/null && ok "media checksum" || bad "media checksum"
(( fail == 0 )) || { printf 'verify-iso: %s is NOT safe to publish\n' "${iso}" >&2; exit 1; }
printf 'verify-iso: %s passed\n' "$(basename "${iso}")"
