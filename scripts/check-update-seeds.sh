#!/usr/bin/env bash
# perihelion-update refreshes the home folders' copies of Perihelion's
# defaults (build/lib.sh: user_default_pairs). Every default %post seeds
# (seed_user_file in build/*.sh) must be on that list, or a later update
# would leave it behind for good. The drawer's files (seed_drawer) are
# covered on their own; favourites.json and the wallpaper setting are the
# user's own and stay out.
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PERIHELION_SRC="${repo_dir}"
# shellcheck source=build/lib.sh
source "${repo_dir}/build/lib.sh"
trap - ERR

listed=$(user_default_pairs | awk '{ print $2 }' | sort -u)
fail=0
while read -r rel; do
    [[ -n ${rel} ]] || continue
    case ${rel} in
        # the user's own choices, not defaults to follow
        .config/quickshell/appdrawer/favourites.json | .config/perihelion/wallpaper) continue ;;
    esac
    if ! grep -qxF "${rel}" <<< "${listed}"; then
        echo "FAIL  seeded but not refreshed by perihelion-update: ${rel} (add it to user_default_pairs)"
        fail=1
    fi
done < <(grep -hoE '^[[:space:]]*seed_user_file[[:space:]]+[^[:space:]]+[[:space:]]+\.config/[^[:space:]]+' \
    "${repo_dir}"/build/*.sh | awk '{ print $3 }' | sort -u)

# Each listed default exists in the image tree (system_files) or comes from
# the shell (the bar's cava.conf, install_shell_files).
while read -r src rel; do
    [[ -n ${src} ]] || continue
    if [[ ! -f "${repo_dir}/system_files/common/usr/share/perihelion/${src}" &&
          ! -f "${repo_dir}/system_files/mango/usr/share/perihelion/${src}" &&
          ${src} != perihelionbar/cava.conf ]]; then
        echo "FAIL  user_default_pairs names ${src}, which nothing installs"
        fail=1
    fi
done < <(user_default_pairs)
grep -q 'seed_drawer ' "${repo_dir}/build/flavor-mango.sh" || { echo "FAIL  seed_drawer no longer used"; fail=1; }
(( fail == 0 )) && echo "update seeds: every seeded default is refreshed by perihelion-update"
exit "${fail}"
