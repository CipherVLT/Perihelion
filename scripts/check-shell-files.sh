#!/usr/bin/env bash
# What the Mango flavor takes from the pinned perihelion-shell, checked
# without a container, root or a build: the pinned commit is fetched into a
# temp dir, system_files/mango and lib.sh's install_shell_files are applied
# to a stand-in root, and seed_drawer and seed_user_file seed a stand-in
# /etc/skel (PERIHELION_SKEL; no real account is listed or touched). Then:
#
#   (a) the skel holds no Mango config and no border_radius, no build
#       script seeds ~/.config/mango, and the pinned perihelion-session
#       picks the radius at the first login: 12, or 0 with a stand-in
#       NVIDIA driver file (stand-in mango, empty sysfs)
#   (b) icon-scan.sh is mode 755 next to the drawer's QML and in the skel
#   (c) perihelion-wallpaper, perihelion-screenshot and the bar's cava.conf
#       in the stand-in root are byte for byte the pinned shell's files,
#       with their modes, and system_files keeps no copy of them
#
# What it can't cover (dnf, the Zig build, SELinux, a real login): the
# install rehearsal, scripts/test-install.sh, in CI.
#
#   scripts/check-shell-files.sh
#   PERIHELION_SHELL_REPO=../perihelion-shell scripts/check-shell-files.sh   (a local clone)
set -eu
repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ref=$(tr -d '[:space:]' < "${repo_dir}/build/refs/perihelionbar.ref")
url=$(sed -n 's/^PERIHELIONBAR_REPO=//p' "${repo_dir}/build/install-perihelionbar.sh")
shell_repo=${PERIHELION_SHELL_REPO:-${url}}
[ -n "${ref}" ] && [ -n "${shell_repo}" ] || { echo "no pinned ref or shell repository" >&2; exit 1; }

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
cleanup() { rm -rf -- "${t:?}"; }
trap cleanup EXIT

fail=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fail=1; fi; }

echo "perihelion-shell ${ref:0:7} from ${shell_repo}"
src="${t}/shell"
git init -q "${src}"
git -C "${src}" fetch -q --depth 1 "${shell_repo}" "${ref}"
git -C "${src}" checkout -q --detach FETCH_HEAD
[ "$(git -C "${src}" rev-parse HEAD)" = "${ref}" ] || { echo "fetched the wrong commit" >&2; exit 1; }

# The build's own functions, on a stand-in root and skel, with no accounts.
export PERIHELION_SRC="${repo_dir}"
# shellcheck source=build/lib.sh
source "${repo_dir}/build/lib.sh"
regular_users() { :; }
root="${t}/root"
export PERIHELION_SKEL="${root}/etc/skel"
mkdir -p "${root}" "${PERIHELION_SKEL}"
drawer="${root}/usr/share/perihelion/quickshell/appdrawer"
# Same order as the image: the flavor's files, then the shell's on top.
apply_system_files mango "${root}"
install_shell_files "${src}" "${root}"
seed_drawer "${drawer}"
seed_user_file "${root}/usr/share/perihelion/perihelionbar/cava.conf" .config/perihelionbar/cava.conf

echo "(a) corner radius"
check test ! -e "${PERIHELION_SKEL}/.config/mango"
no_radius_in_skel() { ! grep -rqs '^border_radius=' "${PERIHELION_SKEL}"; }
check no_radius_in_skel
no_mango_seeding() { ! grep -nE 'seed_user_file[^#]*\.config/mango' "${repo_dir}"/build/*.sh; }
check no_mango_seeding
check grep -qx 'border_radius=0' "${src}/desktop/mango/cfg/appearance.conf"
mkdir -p "${t}/bin" "${t}/sys"
# shellcheck disable=SC2016  # expands when the stub runs
printf '#!/bin/sh\necho "$*" >> "$HOME/mango-ran"\n' > "${t}/bin/mango"
chmod 755 "${t}/bin/mango"
printf 'NVRM version: stand-in\n' > "${t}/nvidia-version"
# first_login HOME DRIVER_FILE: one login through the pinned session
first_login() {
    mkdir -p "$1"
    env -i HOME="$1" PATH="${t}/bin:/usr/bin:/bin" \
        PERIHELION_MANGO_DEFAULTS="${src}/desktop/mango" NVIDIA_DRIVER_FILE="$2" \
        PERIHELION_SYSFS="${t}/sys" PERIHELIONBAR_LOG_DIR="$1/logs" \
        bash "${src}/desktop/bin/perihelion-session"
    [ -s "$1/mango-ran" ]
}
check first_login "${t}/home-amd" "${t}/no-such-driver-file"
check grep -qx 'border_radius=12' "${t}/home-amd/.config/mango/cfg/appearance.conf"
check first_login "${t}/home-nvidia" "${t}/nvidia-version"
check grep -qx 'border_radius=0' "${t}/home-nvidia/.config/mango/cfg/appearance.conf"

echo "(b) the drawer's icon scan"
mode_is() { [ "$(stat -c %a "$2")" = "$1" ] || { echo "      $2: mode $(stat -c %a "$2")"; return 1; }; }
check mode_is 755 "${drawer}/icon-scan.sh"
check mode_is 755 "${PERIHELION_SKEL}/.config/quickshell/appdrawer/icon-scan.sh"
check cmp -s "${src}/quickshell/appdrawer/icon-scan.sh" "${drawer}/icon-scan.sh"
qml_all_there() {
    local f
    for f in "${src}"/quickshell/appdrawer/*.qml; do
        cmp -s "${f}" "${PERIHELION_SKEL}/.config/quickshell/appdrawer/${f##*/}" || { echo "      missing or differs: ${f##*/}"; return 1; }
    done
}
check qml_all_there

echo "(c) copies match the pinned shell"
# same_as_pinned MODE SHELL_PATH INSTALLED: compared with the commit's own blob
same_as_pinned() {
    git -C "${src}" show "${ref}:$2" | cmp -s - "$3" || { echo "      $3 differs from $2"; return 1; }
    mode_is "$1" "$3"
}
check same_as_pinned 755 desktop/bin/perihelion-wallpaper "${root}/usr/bin/perihelion-wallpaper"
check same_as_pinned 755 desktop/bin/perihelion-screenshot "${root}/usr/bin/perihelion-screenshot"
check same_as_pinned 644 desktop/config/perihelionbar/cava.conf "${root}/usr/share/perihelion/perihelionbar/cava.conf"
check same_as_pinned 644 desktop/config/perihelionbar/cava.conf "${PERIHELION_SKEL}/.config/perihelionbar/cava.conf"
check test ! -e "${repo_dir}/system_files/mango/usr/bin/perihelion-wallpaper"
check test ! -e "${repo_dir}/system_files/mango/usr/bin/perihelion-screenshot"
check test ! -e "${repo_dir}/system_files/mango/usr/share/perihelion/perihelionbar/cava.conf"

if [ "${fail}" -eq 0 ]; then echo "all checks passed"; else echo "some checks FAILED"; fi
exit "${fail}"
