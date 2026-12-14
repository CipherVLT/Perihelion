#!/usr/bin/env bash
# Render the complete kickstart for one flavor:
#   kickstart/base.ks + kickstart/flavors/<flavor>.ks
#   + one %packages section built from the lists the flavor names
#   + kickstart/post.ks
#
# Usage: scripts/render-ks.sh <mango> [OUTPUT]
# Default output: out/perihelion-<flavor>.ks
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flavor=${1:-}
case "${flavor}" in
    mango) ;;
    *) echo "usage: $0 <mango> [OUTPUT]" >&2; exit 1 ;;
esac
output=${2:-"${repo_dir}/out/perihelion-${flavor}.ks"}
flavor_ks="${repo_dir}/kickstart/flavors/${flavor}.ks"

lists=$(sed -n 's/^# PACKAGES:[[:space:]]*//p' "${flavor_ks}")
[[ -n "${lists}" ]] || { echo "${flavor_ks}: no '# PACKAGES:' line" >&2; exit 1; }

mkdir -p "$(dirname "${output}")"
{
    echo "# Perihelion ${flavor} kickstart, rendered by scripts/render-ks.sh. Do not edit;"
    echo "# change kickstart/ and packages/ instead."
    echo
    cat "${repo_dir}/kickstart/base.ks"
    echo
    cat "${flavor_ks}"
    echo
    # --exclude-weakdeps: install only what the lists name and what those
    # packages strictly require, never Fedora's "recommended" extras.
    echo "%packages --exclude-weakdeps"
    for list in ${lists}; do
        file="${repo_dir}/packages/${list}.txt"
        [[ -f "${file}" ]] || { echo "missing package list: ${file}" >&2; exit 1; }
        echo "# --- packages/${list}.txt"
        # Drop comments and blank lines; keep one name per line.
        sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' "${file}"
    done
    echo "%end"
    echo
    sed "s/@FLAVOR@/${flavor}/g" "${repo_dir}/kickstart/post.ks"
    # CI's boot tests only (scripts/boot-test.sh). Never on a published ISO.
    #   1       an unattended install that erases the disk
    #   screen  stops at Anaconda's Installation Summary, for a screenshot
    case "${PERIHELION_KS_TEST:-}" in
        '') ;;
        1)
            echo
            sed "s/@TEST_GREETER@/${PERIHELION_KS_TEST_GREETER:-x11}/g" "${repo_dir}/kickstart/test/unattended.ks" ;;
        screen)
            echo
            cat "${repo_dir}/kickstart/test/screen.ks" ;;
        *) echo "render-ks: PERIHELION_KS_TEST must be 1 or screen" >&2; exit 1 ;;
    esac
} > "${output}"
# The test install also logs the kernel and the report to the serial port.
if [[ "${PERIHELION_KS_TEST:-}" == 1 ]]; then
    sed -i 's|^bootloader --location=mbr$|bootloader --location=mbr --append="console=tty0 console=ttyS0,115200"|' "${output}"
    grep -q 'console=ttyS0' "${output}" || { echo "render-ks: could not add the serial console" >&2; exit 1; }
fi

# The installer must never ask what to install: %packages is complete, and no
# environment (@^name) is chosen or left to the installer's screen.
section=$(sed -n '/^%packages/,/^%end$/p' "${output}")
[[ -n "${section}" ]] || { echo "render-ks: no %packages section in ${output}" >&2; exit 1; }
count=$(grep -cv -e '^%' -e '^#' <<<"${section}" || true)
(( count >= 50 )) || { echo "render-ks: %packages lists only ${count} packages; refusing" >&2; exit 1; }
! grep -q '^@\^' <<<"${section}" || { echo "render-ks: %packages selects an environment (@^...)" >&2; exit 1; }

# The same package may be listed twice across lists; that is harmless for
# Anaconda but usually a mistake, so say so.
dupes=$(sed -n '/^%packages/,/^%end$/p' "${output}" | grep -v -e '^%' -e '^#' | sort | uniq -d)
[[ -z "${dupes}" ]] || echo "note: listed more than once: ${dupes//$'\n'/ }" >&2

if command -v ksvalidator >/dev/null 2>&1; then
    ksvalidator "${output}"
fi
echo "${output}"
