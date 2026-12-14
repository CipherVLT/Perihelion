#!/usr/bin/env bash
# Build a Perihelion installer ISO from Fedora's Server netinstall ISO.
#
# The output boots Fedora's installer (Anaconda) with the flavor's kickstart
# preselected and this repository available at /run/install/repo/perihelion.
# Disk, user, locale and timezone stay interactive; the software selection
# screen is hidden and the %packages section is complete, so the only system
# this ISO installs is Perihelion. The boot menu has Perihelion entries only,
# in both the UEFI and the BIOS menus and in the FAT EFI partition that a USB
# stick boots from. Packages are downloaded during installation.
#
# Adapted from dwm-titus scripts/build-dwm-fedora-installer-iso.sh
# (Chris Titus Tech, MIT).
#
# The input must be a Fedora Server netinstall ISO whose SHA256 is listed in
# scripts/fedora-netinst.ref; anything else is refused.
#
# Usage:
#   scripts/build-iso.sh --flavor mango --download --output out/perihelion-mango.iso
#   scripts/build-iso.sh --flavor mango --input Fedora-Server-netinst-x86_64-45-1.4.iso \
#       --output out/perihelion-mango.iso
#
#   --download   fetch the pinned ISO (last line of fedora-netinst.ref) into
#                out/ if it isn't there yet, verify it, and use it as input
#
# Needs (Fedora): xorriso mtools squashfs-tools-ng python3 rsync isomd5sum curl
#                 (pykickstart for ksvalidator)
set -euo pipefail

err() { printf 'build-iso: %s\n' "$*" >&2; }
usage() { sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; }

flavor='' input_iso='' output_iso='' download=0
while (($# > 0)); do
    case "$1" in
        --flavor) flavor=${2:-}; shift 2 ;;
        --input) input_iso=${2:-}; shift 2 ;;
        --output) output_iso=${2:-}; shift 2 ;;
        --download) download=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) err "unknown argument: $1"; usage >&2; exit 1 ;;
    esac
done
case "${flavor}" in
    mango) ;;
    *) err "--flavor must be mango"; exit 1 ;;
esac
[[ -n "${output_iso}" ]] || { usage >&2; exit 1; }
# PERIHELION_KS_TEST=1 (scripts/boot-test.sh only) makes an ISO that erases
# the disk without asking: it must be impossible to mistake for a real one.
# PERIHELION_KS_TEST=screen (installer screen check) and
# PERIHELION_TEST_SHOW_SOFTWARE_SPOKE=1 (its negative control) also make
# test-only ISOs.
if [[ -n "${PERIHELION_KS_TEST:-}${PERIHELION_TEST_SHOW_SOFTWARE_SPOKE:-}" && "$(basename "${output_iso}")" != *boottest* ]]; then
    err "PERIHELION_KS_TEST / PERIHELION_TEST_SHOW_SOFTWARE_SPOKE build test ISOs; the name must contain 'boottest'"
    exit 1
fi
(( download )) || [[ -n "${input_iso}" ]] || { err "give --input ISO or --download"; exit 1; }
# No ISO with an uncredited wallpaper (or a placeholder credit).
"$(dirname "${BASH_SOURCE[0]}")/check-credits.sh"
for command in xorriso mcopy mdir cmp gensquashfs rdsquashfs python3 rsync implantisomd5 checkisomd5 sha256sum; do
    command -v "${command}" >/dev/null 2>&1 || { err "missing required command: ${command}"; exit 1; }
done

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pins="${repo_dir}/scripts/fedora-netinst.ref"
pin_lines=$(grep -v -e '^#' -e '^[[:space:]]*$' "${pins}")
[[ -n "${pin_lines}" ]] || { err "no ISOs pinned in ${pins}"; exit 1; }

# Fedora's redirector sometimes picks a mirror with a broken (expired) TLS
# certificate. Try it, then Fedora's own master and kernel.org's mirror. The
# files' content is checked either way: the ISO against its pinned SHA256 and
# Fedora's GPG-signed CHECKSUM file.
fetch_fedora() { # url output [curl options...]
    local url=$1 out=$2 try
    shift 2
    for try in "${url}" \
        "${url/https:\/\/download.fedoraproject.org\/pub\//https://dl.fedoraproject.org/pub/}" \
        "${url/https:\/\/download.fedoraproject.org\/pub\//https://mirrors.kernel.org/}"; do
        curl --fail --location --retry 3 "$@" -o "${out}" "${try}" && return 0
        printf 'download failed from %s; trying the next source\n' "${try}" >&2
        rm -f "${out}"
    done
    return 1
}

if (( download )); then
    read -r pin_name pin_sha pin_url pin_checksum <<<"$(tail -n 1 <<<"${pin_lines}")"
    input_iso="${repo_dir}/out/$(basename "${pin_url}")"
    if [[ ! -f "${input_iso}" ]]; then
        command -v curl >/dev/null || { err "missing required command: curl"; exit 1; }
        mkdir -p "${repo_dir}/out"
        printf 'Downloading Fedora %s netinstall...\n' "${pin_name}"
        fetch_fedora "${pin_url}" "${input_iso}.part" || { err "could not download ${pin_url}"; exit 1; }
        mv -f "${input_iso}.part" "${input_iso}"
    fi
    # Fedora's GPG-signed CHECKSUM file must list the same SHA256 as the pin.
    if [[ -n "${pin_checksum:-}" ]]; then
        release=${pin_name%%-*}
        # Fedora's release key, wherever fedora-gpg-keys puts it.
        key=$(rpm -ql fedora-gpg-keys 2>/dev/null | grep -E "RPM-GPG-KEY-fedora-${release}-(primary|x86_64)\$" | head -n 1)
        if [[ -n "${key}" && -f "${key}" ]] && command -v gpgv >/dev/null && command -v gpg >/dev/null; then
            sums="${repo_dir}/out/$(basename "${pin_checksum}")"
            fetch_fedora "${pin_checksum}" "${sums}" -s || { err "could not download ${pin_checksum}"; exit 1; }
            gpg --dearmor < "${key}" > "${sums}.key"
            if ! gpgv --keyring "${sums}.key" "${sums}" 2>/dev/null; then
                err "the GPG signature on $(basename "${sums}") does not check out with ${key}"
                exit 1
            fi
            if ! grep -qE "^SHA256 \($(basename "${pin_url}")\) = ${pin_sha}\$" "${sums}"; then
                err "Fedora's signed CHECKSUM file does not list ${pin_sha} for $(basename "${pin_url}"); it lists:"
                grep -F "$(basename "${pin_url}")" "${sums}" >&2 || cat "${sums}" >&2
                exit 1
            fi
            printf "Fedora's signed CHECKSUM file confirms %s\n" "${pin_sha}"
            rm -f "${sums}.key"
        else
            if [[ -n "${PERIHELION_REQUIRE_SIGNED:-}" ]]; then
                err "cannot check Fedora's signed CHECKSUM (no gpgv, or no Fedora ${release} key in fedora-gpg-keys)"
                rpm -ql fedora-gpg-keys 2>/dev/null | grep -- "-${release}" >&2 || true
                exit 1
            fi
            printf 'note: no gpgv or Fedora %s key here; skipping the signed CHECKSUM check\n' "${release}"
        fi
    fi
fi
[[ -f "${input_iso}" ]] || { err "input ISO not found: ${input_iso}"; exit 1; }

# Only a pinned, unmodified Fedora installer is accepted.
printf 'Checking %s...\n' "$(basename "${input_iso}")"
input_sha=$(sha256sum "${input_iso}" | cut -d' ' -f1)
fedora_release=$(awk -v sha="${input_sha}" '$2 == sha { print $1; exit }' <<<"${pin_lines}")
if [[ -z "${fedora_release}" ]]; then
    err "${input_iso} (sha256 ${input_sha}) is not a pinned Fedora netinstall ISO; see ${pins}"
    exit 1
fi
# Only the Server netinstall media: its volume label is Fedora-S-dvd-x86_64-<release>.
volume=$(dd if="${input_iso}" bs=1 skip=$((16 * 2048 + 40)) count=32 status=none | tr -d '\0' | sed 's/ *$//')
if [[ "${volume}" != "Fedora-S-dvd-x86_64-${fedora_release%%-*}" ]]; then
    err "${input_iso} is not Fedora Server x86_64 ${fedora_release%%-*} media (volume label '${volume}')"
    exit 1
fi
printf 'Input is Fedora Server netinstall %s (%s)\n' "${fedora_release}" "${volume}"
work_dir="$(mktemp -d)"
tmp_output=
trap 'rm -rf "${work_dir}"; [[ -z ${tmp_output} ]] || rm -f "${tmp_output}"' EXIT

if [[ -f "${repo_dir}/branding/wallpapers/CREDITS.local" ]]; then
    printf 'Including wallpapers from scripts/fetch-wallpapers.sh (personal-use artwork:\n'
    printf 'this ISO is for your own machines; do not publish it).\n'
fi

ks_file="${work_dir}/perihelion.ks"
"${repo_dir}/scripts/render-ks.sh" "${flavor}" "${ks_file}" >/dev/null

# The payload the installer copies into the new system. Only what the
# %post steps need: no Git history, no build output, no ISOs.
payload_dir="${work_dir}/perihelion"
rsync -a --delete \
    --exclude='.git/' --exclude='out/' --exclude='*.iso' \
    --exclude='.env' --exclude='.env.*' \
    "${repo_dir}/" "${payload_dir}/"

# Record exactly which Perihelion commit this ISO was built from; the
# installed system keeps it in /usr/share/perihelion/release.
commit=${PERIHELION_COMMIT:-}
if [[ -z "${commit}" ]]; then
    commit=$(git -C "${repo_dir}" rev-parse --short HEAD 2>/dev/null || echo unknown)
    if [[ "${commit}" != unknown && -n "$(git -C "${repo_dir}" status --porcelain 2>/dev/null)" ]]; then
        commit="${commit}-modified"
    fi
fi
cat > "${payload_dir}/BUILD" <<EOF
PERIHELION_COMMIT=${commit}
PERIHELION_ISO_BUILT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
PERIHELION_FEDORA_ISO=${fedora_release}
EOF
printf 'Perihelion commit %s\n' "${commit}"

# Boot menus. Three copies of the installer menu exist on Fedora x86_64 media,
# and a stick written with dd boots a different one from a CD:
#   /EFI/BOOT/grub.cfg       UEFI, ISO 9660 file system (CD/DVD)
#   /boot/grub2/grub.cfg     BIOS
#   ::/EFI/BOOT/grub.cfg     UEFI, inside the FAT EFI partition (a USB stick
#                            boots this one, not the ISO 9660 file)
# All three are rewritten by scripts/patch-grub.py into a menu with Perihelion
# entries only, each passing inst.ks=<the install media>:/perihelion.ks. A
# stock entry left in any of them is a way to a plain Fedora installer.
# PERIHELION_EXTRA_BOOT_ARGS: extra installer arguments (the boot test's
# serial console); empty for normal ISOs.
extra_args=${PERIHELION_EXTRA_BOOT_ARGS:-}
patch_menu() { # stock-cfg patched-cfg label
    "${repo_dir}/scripts/patch-grub.py" patch "$1" "$2" --extra "${extra_args}" || {
        err "could not rewrite the boot menu: $3; the stock menu was:"
        sed 's/^/    | /' "$1" >&2
        exit 1
    }
}
grub_args=()
for grub_path in /EFI/BOOT/grub.cfg /boot/grub2/grub.cfg; do
    grub_cfg="${work_dir}/${grub_path//\//_}"
    xorriso -osirrox on -indev "${input_iso}" -extract "${grub_path}" "${grub_cfg}" >/dev/null 2>&1 || {
        err "could not read ${grub_path} from the input ISO"; exit 1; }
    patch_menu "${grub_cfg}" "${grub_cfg}.patched" "${grub_path}"
    grub_args+=(-map "${grub_cfg}.patched" "${grub_path}")
done

# The FAT EFI partition. Fedora's media have it as GPT partition 2 and as the
# El Torito UEFI image, the same bytes; both must end up patched, so the one
# patched image is appended as partition 2 and named as the El Torito image.
boot_dir="${work_dir}/boot"
xorriso -osirrox on -indev "${input_iso}" -extract_boot_images "${boot_dir}" >/dev/null 2>&1
efi_image="${boot_dir}/gpt_part2_efi.img"
if [[ ! -s "${efi_image}" || ! -s "${boot_dir}/eltorito_img2_uefi.img" ]] ||
    ! cmp -s "${efi_image}" "${boot_dir}/eltorito_img2_uefi.img"; then
    err "expected Fedora x86_64 media with one shared GPT partition 2 / El Torito EFI image; found:"
    ls -l "${boot_dir}" >&2
    exit 1
fi
mcopy -i "${efi_image}" ::/EFI/BOOT/grub.cfg "${work_dir}/esp-grub.cfg" || {
    err "no /EFI/BOOT/grub.cfg in the EFI partition"; mdir -/ -i "${efi_image}" :: >&2 || true; exit 1; }
patch_menu "${work_dir}/esp-grub.cfg" "${work_dir}/esp-grub.cfg.patched" "the EFI partition's /EFI/BOOT/grub.cfg"
mcopy -o -i "${efi_image}" "${work_dir}/esp-grub.cfg.patched" ::/EFI/BOOT/grub.cfg

# product.img: Anaconda loads /images/product.img from the media, and the
# configuration in it (branding/anaconda) hides the software selection screen
# and sets desktop storage defaults. PERIHELION_TEST_SHOW_SOFTWARE_SPOKE=1
# (boottest ISOs only) leaves the screen visible: the negative control that
# shows the installer-screen check can actually see that screen.
branding_dir="${repo_dir}/branding/anaconda"
conf_file="etc/anaconda/conf.d/90-perihelion.conf"
[[ -f "${branding_dir}/${conf_file}" ]] || { err "missing ${branding_dir}/${conf_file}"; exit 1; }
staged_branding="${work_dir}/anaconda-branding"
cp -a "${branding_dir}" "${staged_branding}"
if [[ -n "${PERIHELION_TEST_SHOW_SOFTWARE_SPOKE:-}" ]]; then
    sed -i '/^hidden_spokes =/,/^$/d' "${staged_branding}/${conf_file}"
    printf 'note: TEST ISO: the software selection screen is NOT hidden\n'
fi
product_img="${work_dir}/product.img"
gensquashfs --all-root --pack-dir "${staged_branding}" "${product_img}" >/dev/null
if xorriso -indev "${input_iso}" -find /images -name product.img 2>/dev/null | grep -q product.img; then
    printf 'note: the input ISO already has /images/product.img; replacing it\n'
fi

output_dir="$(dirname "${output_iso}")"
mkdir -p "${output_dir}"
tmp_output="$(mktemp "${output_dir}/.$(basename "${output_iso}").tmp.XXXXXX")"
rm -f "${tmp_output}"

xorriso -indev "${input_iso}" -outdev "${tmp_output}" \
    -boot_image any replay \
    -append_partition 2 0xef "${efi_image}" \
    -boot_image any efi_path=--interval:appended_partition_2:all:: \
    -map "${ks_file}" /perihelion.ks \
    -map "${payload_dir}" /perihelion \
    -map "${product_img}" /images/product.img \
    "${grub_args[@]}"

# Rewriting the ISO drops Fedora's media checksum, and the default boot
# entry checks it (rd.live.check). Implant and verify a fresh one.
implantisomd5 --force --supported-iso "${tmp_output}"
checkisomd5 "${tmp_output}"

# Nothing leaves this script unless it can only install Perihelion.
verify_mode=release
[[ -z "${PERIHELION_KS_TEST:-}${PERIHELION_TEST_SHOW_SOFTWARE_SPOKE:-}" ]] || verify_mode=test
"${repo_dir}/scripts/verify-iso.sh" "${tmp_output}" "${verify_mode}"

mv -f "${tmp_output}" "${output_iso}"
tmp_output=
printf 'Created %s (%s, from Fedora Server %s)\n' "${output_iso}" "${flavor}" "${fedora_release}"
