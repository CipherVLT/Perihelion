#!/usr/bin/env bash
# Download extra wallpapers into branding/wallpapers/ for a personal local build.
#
# These are Kurzgesagt – In a Nutshell artwork (some color-shifted to
# Catppuccin Mocha), collected in https://github.com/teowelton/Wallpapers.
# Kurzgesagt has not released them under an open license: they are free for
# private, personal use. That is why they are not stored in this repository
# and are .gitignored. An ISO built with them is for your own machines only;
# do not publish one without Kurzgesagt's permission.
#
# They are added next to Perihelion's own artwork, which stays the default
# (edit DEFAULT to change that). Their credits go to CREDITS.local, which is
# not committed either; build-iso.sh warns while that file is there. To go back:
# delete the black-hole-* files and CREDITS.local.
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${repo_dir}/branding/wallpapers"
base=https://raw.githubusercontent.com/teowelton/Wallpapers/main

# <file name in branding/wallpapers> <path in teowelton/Wallpapers>
wallpapers=(
    "black-hole-2-mocha.png catppuccin/mocha/kurzgesagt/Black_Hole_2-Catppuccin_Mocha.png"
    "black-hole-3-mocha.png catppuccin/mocha/kurzgesagt/Black_Hole_3-Catppuccin_Mocha.png"
    "black-hole-1.png unthemed/kurzgesagt/Black_Hole_1.png"
)

echo "These wallpapers are Kurzgesagt artwork, free for private, personal use."
echo "ISOs built with them are for your own machines; don't publish them."
mkdir -p "${dest}"
for entry in "${wallpapers[@]}"; do
    read -r name path <<<"${entry}"
    if [[ -s "${dest}/${name}" ]]; then
        echo "have ${name}"
        continue
    fi
    curl --fail --location --silent --show-error --retry 3 -o "${dest}/${name}.part" "${base}/${path}"
    mv -f "${dest}/${name}.part" "${dest}/${name}"
    echo "got  ${name}"
done
{
    echo "# Written by scripts/fetch-wallpapers.sh; personal builds only."
    for entry in "${wallpapers[@]}"; do
        read -r name path <<<"${entry}"
        title=$(basename "${path}" .png)
        printf '\n[%s]\nTitle: %s\nArtist: Kurzgesagt - In a Nutshell (https://kurzgesagt.org/), via teowelton/Wallpapers\nLicense: no open license; private, personal use only\n' \
            "${name}" "${title//_/ }"
    done
} > "${dest}/CREDITS.local"
echo "credits: branding/wallpapers/CREDITS.local"
