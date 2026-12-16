# Shared helpers for the Perihelion %post scripts. Sourced, not executed.
# shellcheck shell=bash

: "${PERIHELION_SRC:?PERIHELION_SRC must point at the copied repository}"

log() { printf '[perihelion] %s\n' "$*"; }
die() { printf '[perihelion] ERROR: %s\n' "$*" >&2; exit 1; }

# Any command that fails under `set -e` names itself and its line in the
# %post log (/root/perihelion-post.log), instead of a bare non-zero exit.
set -E
trap 'printf "[perihelion] ERROR: \"%s\" failed (exit %s) at %s:%s\n" "${BASH_COMMAND}" "$?" "${BASH_SOURCE[0]##*/}" "${LINENO}" >&2' ERR

# apply_system_files FLAVOR [ROOT]
# Copy a flavor's system_files tree onto / (or ROOT: a temp dir in
# scripts/check-shell-files.sh).
# Never `cp -a`: it also copies SELinux labels (security.selinux xattrs),
# which stamps the installer's temporary-file label onto /etc, /usr/bin and
# friends; with SELinux enforcing, journald, logind and the login screen
# then fail at boot. Copy content and modes only, then let the policy label
# everything (relabel_system at the end of %post).
apply_system_files() {
    local tree="${PERIHELION_SRC}/system_files/$1" root=${2:-/}
    [[ -d "${tree}" ]] || die "missing system_files/$1"
    cp -R --preserve=mode,timestamps --no-preserve=ownership,context,xattr "${tree}/." "${root%/}/"
}

# Give everything Perihelion wrote its correct SELinux label. Runs last in
# %post; also schedules a full relabel on first boot as a safety net.
# GTK finds icons through each theme's icon-theme.cache and trusts it: an
# icon added after the cache was built (Strata and Perihelion Bar Config
# install theirs into hicolor) shows as a "?" until the cache is rebuilt.
refresh_icon_caches() {
    command -v gtk-update-icon-cache >/dev/null 2>&1 || return 0
    local theme
    for theme in /usr/share/icons/*/; do
        [[ -f "${theme}index.theme" ]] || continue
        gtk-update-icon-cache -qf "${theme}" 2>/dev/null || true
    done
    log "icons: caches rebuilt"
}

relabel_system() {
    if command -v restorecon >/dev/null 2>&1; then
        log "selinux: restoring labels"
        restorecon -RF /etc /usr /opt /var/lib /var/tmp /home /root 2>&1 | tail -n 5 || true
    fi
    if [[ -f /etc/selinux/config ]] && ! grep -q '^SELINUX=disabled' /etc/selinux/config; then
        touch /.autorelabel
        log "selinux: full relabel scheduled for first boot (one extra reboot)"
    fi
}

# Regular accounts Anaconda created (UID 1000-59999 with a /home directory).
regular_users() {
    awk -F: '$3 >= 1000 && $3 < 60000 && $6 ~ "^/home/" && $7 !~ /(nologin|false)$/ { print $1 }' /etc/passwd
}

# seed_user_file SOURCE RELATIVE_PATH [MODE]
# Anaconda creates the user before %post runs, so files added to /etc/skel
# here never reach that account. Install into /etc/skel (future accounts)
# and into each existing account, without replacing a file that exists.
# MODE defaults to 644. PERIHELION_SKEL replaces /etc/skel for
# scripts/check-shell-files.sh, which also lists no users.
seed_user_file() {
    local src=$1 rel=$2 mode=${3:-644} user home group
    install -Dm"${mode}" "${src}" "${PERIHELION_SKEL:-/etc/skel}/${rel}"
    while read -r user; do
        [[ -n "${user}" ]] || continue
        home=$(getent passwd "${user}" | cut -d: -f6)
        group=$(id -gn "${user}")
        [[ -e "${home}/${rel}" ]] && continue
        install -d -o "${user}" -g "${group}" "$(dirname "${home}/${rel}")"
        # install -d only sets owner on the last directory; fix the parents
        # it may have created under the home folder.
        local d
        d=$(dirname "${rel}")
        while [[ "${d}" != . && "${d}" != / ]]; do
            chown "${user}:${group}" "${home}/${d}"
            d=$(dirname "${d}")
        done
        install -m"${mode}" -o "${user}" -g "${group}" "${src}" "${home}/${rel}"
    done < <(regular_users)
}

# seed_user_link TARGET RELATIVE_PATH
# seed_user_file for a symbolic link: RELATIVE_PATH in /etc/skel and in each
# existing account points at TARGET. A file or link already there is kept.
seed_user_link() {
    local target=$1 rel=$2 skel="${PERIHELION_SKEL:-/etc/skel}" user home group d
    install -d "$(dirname "${skel}/${rel}")"
    ln -sfn "${target}" "${skel}/${rel}"
    while read -r user; do
        [[ -n "${user}" ]] || continue
        home=$(getent passwd "${user}" | cut -d: -f6)
        group=$(id -gn "${user}")
        [[ -e "${home}/${rel}" || -L "${home}/${rel}" ]] && continue
        d=$(dirname "${rel}")
        install -d -o "${user}" -g "${group}" "${home}/${d}"
        while [[ "${d}" != . && "${d}" != / ]]; do
            chown "${user}:${group}" "${home}/${d}"
            d=$(dirname "${d}")
        done
        ln -s "${target}" "${home}/${rel}"
        chown -h "${user}:${group}" "${home}/${rel}"
    done < <(regular_users)
}

# install_wallpapers [ROOT]
# branding/wallpapers into /usr/share/backgrounds/perihelion, where
# perihelion-wallpaper, perihelion-theme and the Super+Shift+W picker look:
# the images, CREDITS, and default.png, a link to the one DEFAULT names.
# Every user starts with that default written down as their wallpaper: the
# lock screen and the desktop cards' glass read only the user's own setting.
# It names default.png, not the image, so it follows a later default.
# The app drawer lists (and downloads into) ~/Pictures/Wallpapers, so each
# image gets a link in there; the folder itself stays the user's to write.
install_wallpapers() {
    local root=${1:-/} walls="${PERIHELION_SRC}/branding/wallpapers" name f setting
    local dest=/usr/share/backgrounds/perihelion
    root=${root%/}
    install -d "${root}${dest}"
    local files=()
    for f in "${walls}"/*.png "${walls}"/*.jpg; do
        [[ -f "${f}" ]] && files+=("${f}")
    done
    if (( ! ${#files[@]} )); then
        log "wallpapers: none in branding/wallpapers; plain backgrounds"
        return 0
    fi
    install -m644 "${files[@]}" "${root}${dest}/"
    [[ ! -f "${walls}/CREDITS" ]] || install -m644 "${walls}/CREDITS" "${root}${dest}/CREDITS"
    name=$(cat "${walls}/DEFAULT" 2>/dev/null || true)
    [[ -n "${name}" && -f "${root}${dest}/${name}" ]] || die "DEFAULT wallpaper '${name}' not found"
    ln -sfn "${name}" "${root}${dest}/default.png"
    setting=$(mktemp)
    printf 'image %s\n' "${dest}/default.png" > "${setting}"
    seed_user_file "${setting}" .config/perihelion/wallpaper
    rm -f "${setting}"
    for f in "${files[@]}"; do
        seed_user_link "${dest}/${f##*/}" "Pictures/Wallpapers/${f##*/}"
    done
    log "wallpapers: ${#files[@]} installed, default ${name}"
}

# install_shell_files SRC ROOT
# Files the Mango flavor takes straight from the pinned perihelion-shell
# checkout SRC, so the image keeps no second copy to fall behind. ROOT is /
# in the image (install-perihelionbar.sh) and a temp dir in
# scripts/check-shell-files.sh.
#   the app drawer: its QML (644) and the scripts it runs, such as
#   icon-scan.sh (755), in /usr/share/perihelion/quickshell/appdrawer
#   perihelion-wallpaper: Perihelion's one wallpaper owner (swaybg), which
#   recolors the desktop through perihelion-theme and logs to theme.log
#   perihelion-screenshot: one at a time, the selection times out
#   the bar's cava.conf (PulseAudio input, sleeps in silence), seeded per
#   user by flavor-mango.sh
install_shell_files() {
    local src=$1 root=${2%/}
    local drawer="${root}/usr/share/perihelion/quickshell/appdrawer"
    install -d "${drawer}"
    install -m644 "${src}"/quickshell/appdrawer/*.qml "${drawer}/"
    install -m755 "${src}"/quickshell/appdrawer/*.sh "${drawer}/"
    [[ -x "${drawer}/icon-scan.sh" ]] || die "app drawer: no icon-scan.sh in perihelion-shell"
    install -Dm755 "${src}/desktop/bin/perihelion-wallpaper" "${root}/usr/bin/perihelion-wallpaper"
    install -Dm755 "${src}/desktop/bin/perihelion-screenshot" "${root}/usr/bin/perihelion-screenshot"
    install -Dm644 "${src}/desktop/config/perihelionbar/cava.conf" "${root}/usr/share/perihelion/perihelionbar/cava.conf"
}

# seed_drawer DIR
# The app drawer's files from DIR (where install_shell_files put them) into
# ~/.config/quickshell/appdrawer, the only place Quickshell reads a config
# from; its scripts keep their executable bit.
seed_drawer() {
    local dir=$1 f
    for f in "${dir}"/*.qml; do
        seed_user_file "${f}" ".config/quickshell/appdrawer/${f##*/}"
    done
    for f in "${dir}"/*.sh; do
        seed_user_file "${f}" ".config/quickshell/appdrawer/${f##*/}" 755
    done
}

# set_bar_font
# perihelionbar draws text with one TTF file; point the shipped bar and shell
# configs at the installed JetBrainsMono Nerd Font (perihelionbar's own
# default is Arch's path). Regular weight by file name (fontconfig style
# matching picked ExtraBold). Run by flavor-mango.sh and update-system.sh,
# after system_files put the @FONT_PATH@ templates in place.
set_bar_font() {
    local share=${PERIHELION_SHARE:-/usr/share/perihelion} font f
    font=$(fc-list --format '%{file}\n' | grep -m1 '/JetBrainsMonoNerdFont-Regular\.ttf$' || true)
    [[ -n "${font}" && -f "${font}" ]] || die "JetBrainsMono Nerd Font not found (needed by perihelionbar)"
    log "perihelionbar font ${font}"
    for f in "${share}/perihelionbar/config.json" "${share}/perihelionbar/shell.json"; do
        sed -i "s|@FONT_PATH@|${font}|" "${f}"
        grep -q "\"font_path\": \"${font}\"" "${f}" || die "could not set the font_path in ${f}"
        chmod 644 "${f}"
    done
}

# user_default_pairs
# Every file %post copies from /usr/share/perihelion into the home folders
# (seed_user_file in common-post.sh and flavor-mango.sh): "<path under
# /usr/share/perihelion> <path under the home folder>". The app drawer's
# files (quickshell/appdrawer/*.qml, *.sh) are handled by
# refresh_user_defaults on their own. scripts/check-update-seeds.sh keeps
# this list complete. Left out on purpose: the drawer's favourites.json
# (the user's pins, never a default to follow).
user_default_pairs() {
    cat <<'EOF'
gtk/settings.ini .config/gtk-3.0/settings.ini
gtk/settings.ini .config/gtk-4.0/settings.ini
qt6ct/qt6ct.conf .config/qt6ct/qt6ct.conf
cava/config .config/cava/config
fastfetch/config.jsonc .config/fastfetch/config.jsonc
perihelionbar/config.json .config/perihelionbar/config.json
perihelionbar/shell.json .config/perihelionbar/shell.json
perihelionbar/matugen.json .config/perihelionbar/matugen.json
perihelionbar/cava.conf .config/perihelionbar/cava.conf
perihelionbar/widgets-disabled .config/perihelionbar/widgets-disabled
perihelionbar/wallpaper-dirs .config/perihelionbar/wallpaper-dirs
fuzzel/fuzzel.ini .config/fuzzel/fuzzel.ini
btop/btop.conf .config/btop/btop.conf
kitty/kitty.conf .config/kitty/kitty.conf
EOF
}

# user_homes
# "<user> <home>" for every regular account (regular_users).
user_homes() {
    local user
    while read -r user; do
        [[ -n "${user}" ]] && printf '%s %s\n' "${user}" "$(getent passwd "${user}" | cut -d: -f6)"
    done < <(regular_users)
}

# refresh_user_defaults OLD_SHARE
# After an update (update-system.sh): OLD_SHARE is a copy of
# /usr/share/perihelion from before it. A home folder's copy of a default
# that is still byte-for-byte the old default was never changed by its
# user, so it is replaced with the new one; a copy that differs is the
# user's own and stays (and is listed). Missing copies are not created,
# except the app drawer's files: its QML is one program, and a new or
# missing file breaks it. /etc/skel (new accounts) follows the same rule.
refresh_user_defaults() {
    local old=$1 share=${PERIHELION_SHARE:-/usr/share/perihelion} skel=${PERIHELION_SKEL:-/etc/skel}
    local user home group src rel f name mode n_new=0 n_kept=0
    local drawer="${share}/quickshell/appdrawer"
    # _refresh_one OWNER GROUP NEW OLD DEST MODE ADD_MISSING
    _refresh_one() {
        local owner=$1 grp=$2 new=$3 prev=$4 dest=$5 m=$6 add=$7 d
        [[ -f "${new}" ]] || return 0
        if [[ ! -e "${dest}" && ! -L "${dest}" ]]; then
            [[ ${add} == 1 && -d "$(dirname "${dest}")" ]] || return 0
        elif [[ -L "${dest}" ]] || ! cmp -s "${dest}" "${prev}"; then
            # changed by its user (or no old default to compare with)
            cmp -s "${dest}" "${new}" || { log "kept (yours): ${dest}"; n_kept=$((n_kept + 1)); }
            return 0
        fi
        cmp -s "${dest}" "${new}" && return 0
        d=$(dirname "${dest}")
        install -m"${m}" "${new}" "${dest}"
        [[ -z "${owner}" ]] || chown "${owner}:${grp}" "${dest}"
        log "updated: ${dest}"
        n_new=$((n_new + 1))
    }
    while read -r user home; do
        if [[ ${user} == - ]]; then group=; else group=$(id -gn "${user}"); fi
        [[ -d "${home}" ]] || continue
        while read -r src rel; do
            [[ -n "${src}" ]] || continue
            _refresh_one "${user#-}" "${group}" "${share}/${src}" "${old}/${src}" "${home}/${rel}" 644 0
        done < <(user_default_pairs)
        for f in "${drawer}"/*.qml "${drawer}"/*.sh; do
            [[ -f "${f}" ]] || continue
            name=${f##*/}
            mode=644
            [[ ${name} == *.sh ]] && mode=755
            _refresh_one "${user#-}" "${group}" "${f}" "${old}/quickshell/appdrawer/${name}" \
                "${home}/.config/quickshell/appdrawer/${name}" "${mode}" 1
        done
    done < <(printf -- '- %s\n' "${skel}"; user_homes)
    unset -f _refresh_one
    log "home folders: ${n_new} default(s) updated, ${n_kept} of your own kept"
}

# Retry a command a few times (mirrors and ziglang.org time out now and then).
retry() {
    local try
    for try in 1 2 3; do
        "$@" && return 0
        log "attempt ${try} failed: $*"
        sleep $((try * 15))
    done
    return 1
}

# verify_boot_to_login
# The last step of %post (and of scripts/test-install.sh): the installed
# system must boot to the SDDM login screen and offer the Perihelion
# session. Every item is listed in the log; any FAIL stops the install with
# an error on screen, instead of a system that boots to a text console.
verify_boot_to_login() {
    local bad=0 exec_line
    _boot_need() { if "$@"; then log "  ok    $*"; else log "  FAIL  $*"; bad=1; fi; }
    _boot_want() { if "$@"; then log "  ok    $*"; else log "  WARN  $* (only the Weston fallback needs it)"; fi; }
    log "boot check: the installed system starts the login screen"
    _boot_need test "$(systemctl get-default)" = graphical.target
    _boot_need test "$(readlink -f /etc/systemd/system/display-manager.service)" = /usr/lib/systemd/system/sddm.service
    _boot_need systemctl -q is-enabled sddm.service
    _boot_need systemctl -q is-enabled perihelion-greeter-watchdog.service
    _boot_need test -f /usr/lib/systemd/system/sddm.service.d/50-perihelion.conf
    _boot_need grep -qx 'Conflicts=getty@tty1.service' /usr/lib/systemd/system/sddm.service.d/50-perihelion.conf
    _boot_need test -x /usr/bin/sddm
    _boot_need compgen -G '/usr/bin/sddm-greeter*'
    _boot_need getent passwd sddm
    _boot_need test -f /etc/pam.d/sddm
    _boot_need test -f /etc/pam.d/sddm-greeter
    _boot_need test -f /usr/lib64/security/pam_systemd.so
    # The greeter's display server: Xorg with the modesetting (every KMS
    # GPU) and libinput drivers, and Qt's X11 platform plugin.
    _boot_need test "$(/usr/libexec/perihelion-greeter-mode)" = x11
    _boot_need test -x /usr/bin/Xorg
    _boot_need test -f /usr/lib64/xorg/modules/drivers/modesetting_drv.so
    _boot_need test -f /usr/lib64/xorg/modules/input/libinput_drv.so
    _boot_need compgen -G '/usr/lib64/qt6/plugins/platforms/libqxcb.so'
    _boot_want test -x /usr/bin/weston
    _boot_want compgen -G '/usr/lib64/weston/kiosk-shell.so'
    _boot_want compgen -G '/usr/lib64/qt6/plugins/platforms/libqwayland*.so'
    _boot_need test -f /usr/share/sddm/themes/pixie/Main.qml
    _boot_need grep -qx 'Current=pixie' /etc/sddm.conf.d/10-perihelion.conf
    # The session the login screen starts
    _boot_need test -f /usr/share/wayland-sessions/perihelion.desktop
    exec_line=$(sed -n 's/^Exec=//p' /usr/share/wayland-sessions/perihelion.desktop | head -n 1)
    _boot_need test -x "${exec_line%% *}"
    _boot_need test -x /usr/bin/mango
    _boot_need test -x /usr/bin/perihelion-session-start
    _boot_need test -f /usr/share/perihelion/mango/config.conf
    unset -f _boot_need _boot_want
    (( bad == 0 )) || die "the installed system would not reach the login screen (FAIL lines above)"
    log "boot check: passed"
}
