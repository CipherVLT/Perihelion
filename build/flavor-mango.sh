#!/usr/bin/env bash
# Mango flavor: Veyl OS keybinds, gaps and look translated to Mango, with
# perihelionbar, swaybg and fuzzel.
set -euo pipefail
# shellcheck source=build/lib.sh
source "${PERIHELION_SRC}/build/lib.sh"

log "mango: $(rpm -q mangowm)"
command -v mango >/dev/null || die "mango binary missing"

apply_system_files mango
rm -f /.gitkeep
chmod 0755 /usr/bin/perihelion-wallpaper /usr/bin/perihelion-screenshot /usr/bin/perihelion-blur /usr/bin/perihelion-weather /usr/local/bin/cmatrix

# Perihelion Bar, Shell and Settings, built from source (our perihelionbar fork).
bash "${PERIHELION_SRC}/build/install-perihelionbar.sh"

share=/usr/share/perihelion
cfg="${share}/mango/config.conf"

# The config must parse with the Mango that was just installed. `mango -p`
# only reads the file; it needs no display.
if ! out=$(mango -p -c "${cfg}" 2>&1); then
    printf '%s\n' "${out}" >&2
    die "Perihelion's Mango config does not parse with $(rpm -q mangowm)"
fi

# Every program the config launches must be installed.
while read -r prog; do
    [[ -n "${prog}" ]] || continue
    command -v "${prog}" >/dev/null 2>&1 || [[ -x "${prog}" ]] || die "Mango config launches ${prog}, which is not installed"
done < <(sed -n -E 's/^(bind[a-z]*|mousebind|axisbind|gesturebind)=[^,]*,[^,]*,spawn,([^ ,]+).*/\2/p; s/^exec_once=([^ ]+).*/\1/p' "${cfg}" "${share}"/mango/cfg/*.conf | sort -u)

# ~/.config/mango is not seeded here, neither in /etc/skel nor for the
# account Anaconda made: perihelion-session copies /usr/share/perihelion/mango
# in at the first login, on the user's own hardware, and picks the corner
# radius there (12, or 0 with NVIDIA's proprietary driver, which the
# installer environment doesn't load). A copy made here would fix the
# radius for good, since the session never touches an existing config.
# perihelionbar draws text with one TTF file; point it at the installed
# JetBrainsMono Nerd Font (perihelionbar's own default is Arch's path).
# Regular weight by file name (fontconfig style matching picked ExtraBold).
font=$(fc-list --format '%{file}\n' | grep -m1 '/JetBrainsMonoNerdFont-Regular\.ttf$' || true)
[[ -n "${font}" && -f "${font}" ]] || die "JetBrainsMono Nerd Font not found (needed by perihelionbar)"
log "mango: perihelionbar font ${font}"
bar_cfg=$(mktemp)
chmod 644 "${bar_cfg}"
sed "s|@FONT_PATH@|${font}|" "${share}/perihelionbar/config.json" > "${bar_cfg}"
grep -q "\"font_path\": \"${font}\"" "${bar_cfg}" || die "could not set perihelionbar's font_path"
install -m644 "${bar_cfg}" "${share}/perihelionbar/config.json"
rm -f "${bar_cfg}"
seed_user_file "${share}/perihelionbar/config.json" .config/perihelionbar/config.json
# perihelionbar-shell: widgets and overview, Macchiato colors (matugen.json is
# what it reads them from), Perihelion apps in the overview dash.
sed -i "s|@FONT_PATH@|${font}|" "${share}/perihelionbar/shell.json"
grep -q "\"font_path\": \"${font}\"" "${share}/perihelionbar/shell.json" || die "could not set perihelionbar-shell's font_path"
seed_user_file "${share}/perihelionbar/shell.json" .config/perihelionbar/shell.json
seed_user_file "${share}/perihelionbar/matugen.json" .config/perihelionbar/matugen.json
# Fedora's cava has no PipeWire input; this one reads PulseAudio instead.
seed_user_file "${share}/perihelionbar/cava.conf" .config/perihelionbar/cava.conf
seed_user_file "${share}/perihelionbar/widgets-disabled" .config/perihelionbar/widgets-disabled
# The app drawer (Quickshell, Super+A): its QML, empty favourites, and the
# folders its wallpaper tab lists (~/Pictures/Wallpapers).
for qml in /usr/share/perihelion/quickshell/appdrawer/*.qml; do
    seed_user_file "${qml}" ".config/quickshell/appdrawer/$(basename "${qml}")"
done
printf '{ "ids": [] }\n' > /usr/share/perihelion/quickshell/appdrawer/favourites.json
seed_user_file /usr/share/perihelion/quickshell/appdrawer/favourites.json .config/quickshell/appdrawer/favourites.json
seed_user_file "${share}/perihelionbar/wallpaper-dirs" .config/perihelionbar/wallpaper-dirs
install -Dm644 "${PERIHELION_SRC}/docs/perihelionbar.md" /usr/share/doc/perihelion/perihelionbar.md
seed_user_file "${share}/fuzzel/fuzzel.ini" .config/fuzzel/fuzzel.ini
# btop uses the theme perihelion-theme writes for each wallpaper
seed_user_file "${share}/btop/btop.conf" .config/btop/btop.conf
# kitty: the system settings plus colors that follow the wallpaper
seed_user_file "${share}/kitty/kitty.conf" .config/kitty/kitty.conf

test -f /usr/share/wayland-sessions/mango.desktop
test -f /usr/share/wayland-sessions/perihelion.desktop
# The login screen offers "Perihelion (MangoWM)" first. SDDM preselects the
# session it remembers in its state file; until someone logs in, that's
# this one. Only written when SDDM has no state yet.
if [[ ! -e /var/lib/sddm/state.conf ]]; then
    install -d /var/lib/sddm
    printf '[Last]\nSession=/usr/share/wayland-sessions/perihelion.desktop\n' > /var/lib/sddm/state.conf
    if getent passwd sddm >/dev/null; then chown -R sddm:sddm /var/lib/sddm; fi
fi
log "mango: done"
