#!/usr/bin/env bash
# perihelion-update without a Perihelion system: the home-folder rules
# (refresh_user_defaults) and the command's own logic (--check, --notify,
# --shell, up to date, --force) against throwaway git repositories, with
# build/update-system.sh replaced by a stand-in that records what it got.
# The real update (packages, the shell build) is rehearsed in
# scripts/test-install.sh. Touches nothing outside its own temp folder.
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
t=$(mktemp -d)
cleanup() { rm -rf -- "${t}"; }
trap cleanup EXIT
fail=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fail=1; fi; }
me=$(id -un)

echo "== refresh_user_defaults: untouched copies follow, the user's own stay"
(
    export PERIHELION_SRC="${repo_dir}" PERIHELION_SHARE="${t}/share" PERIHELION_SKEL="${t}/skel"
    # shellcheck source=build/lib.sh
    source "${repo_dir}/build/lib.sh"
    trap - ERR
    set +e
    user_homes() { printf '%s %s\n' "${me}" "${t}/home"; }
    old="${t}/old" share="${t}/share" home="${t}/home" skel="${t}/skel"
    mkdir -p "${old}"/{fastfetch,kitty,btop,fuzzel,quickshell/appdrawer} \
        "${share}"/{fastfetch,kitty,btop,fuzzel,quickshell/appdrawer} \
        "${home}"/.config/{fastfetch,kitty,btop,quickshell/appdrawer} "${skel}/.config/fastfetch"
    echo old-ff > "${old}/fastfetch/config.jsonc";   echo new-ff > "${share}/fastfetch/config.jsonc"
    echo old-kitty > "${old}/kitty/kitty.conf";      echo new-kitty > "${share}/kitty/kitty.conf"
    echo old-btop > "${old}/btop/btop.conf";         echo new-btop > "${share}/btop/btop.conf"
    echo old-fz > "${old}/fuzzel/fuzzel.ini";        echo new-fz > "${share}/fuzzel/fuzzel.ini"
    echo old-drawer > "${old}/quickshell/appdrawer/Drawer.qml"
    echo new-drawer > "${share}/quickshell/appdrawer/Drawer.qml"
    echo new-tile > "${share}/quickshell/appdrawer/AppTile.qml"
    echo old-theme > "${old}/quickshell/appdrawer/Theme.qml"; echo new-theme > "${share}/quickshell/appdrawer/Theme.qml"
    echo new-scan > "${share}/quickshell/appdrawer/icon-scan.sh"
    cp "${old}/fastfetch/config.jsonc" "${home}/.config/fastfetch/config.jsonc"   # untouched
    cp "${old}/fastfetch/config.jsonc" "${skel}/.config/fastfetch/config.jsonc"
    echo my-kitty > "${home}/.config/kitty/kitty.conf"                          # the user's own
    ln -s /dev/null "${home}/.config/btop/btop.conf"                             # a link: the user's
    cp "${old}/quickshell/appdrawer/Drawer.qml" "${home}/.config/quickshell/appdrawer/Drawer.qml"
    echo my-theme > "${home}/.config/quickshell/appdrawer/Theme.qml"
    out=$(refresh_user_defaults "${old}" 2>&1)
    printf '%s\n' "${out}" | sed 's/^/      /'
    check grep -qx new-ff "${home}/.config/fastfetch/config.jsonc"
    check grep -qx new-ff "${skel}/.config/fastfetch/config.jsonc"
    check grep -qx my-kitty "${home}/.config/kitty/kitty.conf"
    check test -L "${home}/.config/btop/btop.conf"
    check test ! -e "${home}/.config/fuzzel/fuzzel.ini"              # missing configs are not created
    check grep -qx new-drawer "${home}/.config/quickshell/appdrawer/Drawer.qml"
    check grep -qx new-tile "${home}/.config/quickshell/appdrawer/AppTile.qml"   # a new drawer file arrives
    check test -x "${home}/.config/quickshell/appdrawer/icon-scan.sh"
    check test ! -x "${home}/.config/quickshell/appdrawer/AppTile.qml"
    check grep -qx my-theme "${home}/.config/quickshell/appdrawer/Theme.qml"
    check grep -q "kept (yours): ${home}/.config/kitty/kitty.conf" <<< "${out}"
    # a second run changes nothing
    before=$(find "${home}" "${skel}" -type f -exec md5sum {} + | sort | md5sum)
    refresh_user_defaults "${old}" >/dev/null 2>&1
    after=$(find "${home}" "${skel}" -type f -exec md5sum {} + | sort | md5sum)
    same() { [[ $1 == "$2" ]]; }
    check same "${before}" "${after}"
    exit "${fail}"
) || fail=1

echo "== perihelion-update: --check, --notify, --system with stand-in repositories"
cmd="${repo_dir}/system_files/mango/usr/bin/perihelion-update"
bin="${t}/bin" share="${t}/sys/share"
mkdir -p "${bin}" "${share}" "${t}/state"
cat > "${bin}/notify-send" <<EOF
#!/bin/sh
echo "\$*" >> "${t}/notified"
EOF
chmod 755 "${bin}/notify-send"
export PATH="${bin}:${PATH}" PERIHELION_SHARE="${share}" XDG_STATE_HOME="${t}/state" \
    PERIHELION_UPDATE_LOG="${t}/update.log" PERIHELION_UPDATE_LOCK="${t}/update.lock"
git_q() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
# a stand-in perihelion-shell with two commits
git_q init "${t}/shell"
git_q -C "${t}/shell" commit --allow-empty -m one
shell1=$(git -C "${t}/shell" rev-parse HEAD)
git_q -C "${t}/shell" commit --allow-empty -m two
shell2=$(git -C "${t}/shell" rev-parse HEAD)
# a stand-in Perihelion: pins shell1; update-system.sh records its inputs
git_q init "${t}/peri"
mkdir -p "${t}/peri/build/refs"
echo "${shell1}" > "${t}/peri/build/refs/perihelionbar.ref"
cat > "${t}/peri/build/update-system.sh" <<EOF
#!/bin/sh
printf 'src=%s commit=%s shell=%s\n' "\${PERIHELION_SRC##*/}" "\${PERIHELION_COMMIT}" "\${PERIHELIONBAR_REF_OVERRIDE}" >> "${t}/ran"
echo "\${PERIHELIONBAR_REF_OVERRIDE}" > "${share}/perihelionbar.ref"
sed -i "s/^PERIHELION_COMMIT=.*/PERIHELION_COMMIT=\${PERIHELION_COMMIT}/" "${share}/release"
EOF
git_q -C "${t}/peri" add -A
git_q -C "${t}/peri" commit -m one
peri1=$(git -C "${t}/peri" rev-parse HEAD)
export PERIHELION_UPDATE_REPO="${t}/peri" PERIHELION_UPDATE_SHELL_REPO="${t}/shell"
printf 'PERIHELION_FLAVOR=mango\nPERIHELION_COMMIT=%s\n' "${peri1:0:7}" > "${share}/release"
echo "${shell1}" > "${share}/perihelionbar.ref"
rc() { local r=0; "$@" >/dev/null 2>&1 || r=$?; echo "${r}"; }

check test "$(rc "${cmd}" --check)" = 0                           # the ISO's short hash matches
git_q -C "${t}/peri" commit --allow-empty -m two
peri2=$(git -C "${t}/peri" rev-parse HEAD)
check test "$(rc "${cmd}" --check)" = 10
check test "$(rc "${cmd}" --check --notify)" = 10
check test "$(rc "${cmd}" --check --notify)" = 10
check test "$(wc -l < "${t}/notified")" = 1                        # once per new commit
check test "$(rc "${cmd}" --shell 'x;rm')" = 1
check test "$(rc "${cmd}" --bogus)" = 1
if [[ ${EUID} -eq 0 ]]; then
    # root runs the --system part itself (no sudo); the stand-in records it
    check test "$(rc "${cmd}" --no-restart)" = 0
    check grep -qx "src=src commit=${peri2} shell=${shell1}" "${t}/ran"
    check test "$(rc "${cmd}" --check)" = 0
    check test "$(rc "${cmd}" --no-restart)" = 0                   # up to date: nothing runs
    check test "$(wc -l < "${t}/ran")" = 1
    check grep -q 'Already up to date' "${t}/update.log"
    check test "$(rc "${cmd}" --no-restart --force)" = 0
    check test "$(wc -l < "${t}/ran")" = 2
    check test "$(rc "${cmd}" --no-restart --shell main)" = 0       # perihelion-shell's main tip
    check grep -qx "src=src commit=${peri2} shell=${shell2}" "${t}/ran"
    check test "$(rc "${cmd}" --no-restart --shell "${shell1}")" = 0   # a commit
    check test "$(tail -n1 "${t}/ran")" = "src=src commit=${peri2} shell=${shell1}"
    check test "$(rc "${cmd}" --no-restart --shell "${shell1:0:9}")" = 1   # short hashes can't be fetched
    check test -z "$(find /var/tmp -maxdepth 1 -name 'perihelion-update-src.*' -newer "${t}/peri" 2>/dev/null)"
    # --branch reaches the root part: a branch with another pin
    git_q -C "${t}/peri" checkout -b testing
    echo "${shell2}" > "${t}/peri/build/refs/perihelionbar.ref"
    git_q -C "${t}/peri" commit -am pin2
    git_q -C "${t}/peri" checkout main
    peri3=$(git -C "${t}/peri" rev-parse testing)
    check test "$(rc "${cmd}" --no-restart --branch testing)" = 0
    check test "$(tail -n1 "${t}/ran")" = "src=src commit=${peri3} shell=${shell2}"
    check test "$(rc "${cmd}" --branch 'x;y')" = 1
    rm -f "${share}/perihelionbar.ref"
    check test "$(rc "${cmd}" --check)" = 1                        # not a Perihelion install
else
    echo "  (not root: the --system runs are skipped)"
fi
(( fail == 0 )) || { echo "perihelion-update tests: FAILED" >&2; exit 1; }
echo "perihelion-update tests: all passed"
