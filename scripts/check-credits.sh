#!/usr/bin/env bash
# Every wallpaper that goes into an ISO must be credited. Fails when an image
# in branding/wallpapers/ has no section in CREDITS, when its Title, Artist or
# License is missing, empty or still a PLACEHOLDER, or when DEFAULT doesn't
# name one of the images. Run by CI before anything else, by
# scripts/build-iso.sh and by scripts/test-install.sh.
#
# Images from scripts/fetch-wallpapers.sh are credited in CREDITS.local,
# which is never committed (personal builds only).
#
#   scripts/check-credits.sh [FOLDER]     default: branding/wallpapers
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
walls=${1:-"${repo_dir}/branding/wallpapers"}

fail=0
bad() { printf 'check-credits: %s\n' "$*" >&2; fail=1; }

credits=()
for f in "${walls}/CREDITS" "${walls}/CREDITS.local"; do
    [[ -f "${f}" ]] && credits+=("${f}")
done

# field IMAGE NAME: the value of "NAME: ..." in IMAGE's section. Plain bash:
# this runs in a bare Fedora container before any package is installed.
field() {
    local line inside=0 f
    for f in "${credits[@]}"; do
        while IFS= read -r line || [[ -n "${line}" ]]; do
            line=${line%"${line##*[![:space:]]}"}
            if [[ "${line}" == \[*\] ]]; then
                inside=0
                [[ "${line}" == "[$1]" ]] && inside=1
            elif (( inside )) && [[ "${line}" == "$2:"* ]]; then
                line=${line#"$2:"}
                printf '%s\n' "${line#"${line%%[![:space:]]*}"}"
                return 0
            fi
        done < "${f}"
    done
}

shopt -s nullglob
images=("${walls}"/*.png "${walls}"/*.jpg)
shopt -u nullglob
for image in "${images[@]}"; do
    name=${image##*/}
    for key in Title Artist License; do
        value=$(field "${name}" "${key}")
        if [[ -z "${value}" ]]; then
            bad "${name}: no ${key} in CREDITS"
        elif [[ "${value^^}" == *PLACEHOLDER* ]]; then
            bad "${name}: ${key} is still a placeholder in CREDITS"
        fi
    done
done

if (( ${#images[@]} )); then
    default=$(cat "${walls}/DEFAULT" 2>/dev/null || true)
    [[ -n "${default}" && "${default}" != */* && -f "${walls}/${default}" ]] ||
        bad "DEFAULT must name one of the images (it says '${default}')"
fi

if (( fail )); then
    echo "check-credits: fill in branding/wallpapers/CREDITS first" >&2
    exit 1
fi
echo "check-credits: ${#images[@]} wallpaper(s), all credited"
