#!/usr/bin/env bash
# Rehearse a flavor's installation inside a Fedora container, so mistakes in
# the %post scripts fail here instead of in the installer.
#
# Installs the flavor's %packages exactly as the kickstart lists them (no
# weak dependencies, same repositories), creates a regular user the way
# Anaconda does, then runs build/common-post.sh and build/flavor-<f>.sh.
# What a container can't do (boot, start the desktop) is not covered.
#
# Run as root in a throwaway fedora:45 container, never on a real system:
#   podman run --rm -v "$PWD":/src:Z -w /src registry.fedoraproject.org/fedora:45 \
#       scripts/test-install.sh mango
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flavor=${1:-}
case "${flavor}" in
    mango) ;;
    *) echo "usage: $0 <mango>" >&2; exit 1 ;;
esac
[[ -f /run/.containerenv || -f /.dockerenv || "${PERIHELION_TEST_ANYWAY:-}" == 1 ]] || {
    echo "refusing to run outside a container: this installs packages and changes system files" >&2
    exit 1
}

# Wallpapers without a credit (or with a placeholder) stop it here.
"${repo_dir}/scripts/check-credits.sh"

releasever=$(rpm -E %fedora)
ks=$(mktemp)
"${repo_dir}/scripts/render-ks.sh" "${flavor}" "${ks}" >/dev/null
mapfile -t packages < <(sed -n '/^%packages/,/^%end$/p' "${ks}" | grep -v -e '^%' -e '^#' -e '^$')

repos=(
    --repofrompath "terra-install,https://repos.fyralabs.com/terra${releasever}"
    --setopt=terra-install.gpgcheck=0
)

# Containers have no SELinux, so label mistakes can't show up below. Guard
# the one known way to cause them: copying files onto the system with
# `cp -a`, which carries the source's SELinux label along.
if grep -rnE '\bcp +-[a-zA-Z]*a' "${repo_dir}/build" "${repo_dir}/kickstart" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -v '/mnt/sysimage/var/tmp/perihelion'; then
    echo "install scripts must not use cp -a onto the system (copies SELinux labels); use cp -R --preserve=mode,timestamps --no-preserve=ownership,context,xattr" >&2
    exit 1
fi

echo "::group::Install ${#packages[@]} packages (no weak dependencies)"
# tsflags= : container images skip documentation; Anaconda installs it.
dnf5 install -y --setopt=install_weak_deps=False --setopt=tsflags= "${repos[@]}" "${packages[@]}"
echo "::endgroup::"

# Anaconda creates the user before %post runs; do the same.
useradd -m -u 1000 -G wheel tester

echo "::group::%post: common + ${flavor}"
rm -rf /var/tmp/perihelion
cp -a "${repo_dir}" /var/tmp/perihelion
rm -rf /var/tmp/perihelion/.git /var/tmp/perihelion/out
printf 'PERIHELION_COMMIT=%s\n' "${PERIHELION_COMMIT:-test}" > /var/tmp/perihelion/BUILD
export PERIHELION_SRC=/var/tmp/perihelion PERIHELION_FLAVOR="${flavor}" PERIHELION_IN_INSTALLER=1
bash "${PERIHELION_SRC}/build/common-post.sh"
bash "${PERIHELION_SRC}/build/flavor-${flavor}.sh"
bash -c "source ${PERIHELION_SRC}/build/lib.sh && refresh_icon_caches"
bash -c 'source "${PERIHELION_SRC}/build/lib.sh" && relabel_system'
echo "::endgroup::"

echo "::group::Weak dependencies left out (review: anything essential belongs in packages/)"
# Every "Recommends" of an installed package that nothing installed provides.
rpm -qa --qf '[%{=NAME}\t%{RECOMMENDNAME}\n]' | sort -u | while IFS=$'\t' read -r pkg cap; do
    [[ -n "${cap}" && "${cap}" != "(none)" ]] || continue
    case "${cap}" in \(*) continue ;; esac   # rich dependencies: skip
    rpm -q --whatprovides "${cap}" >/dev/null 2>&1 || printf '  %-40s recommended by %s\n' "${cap}" "${pkg}"
done | sort
echo "::endgroup::"

echo "::group::Checks"
fail=0
# The build packages came with the install (packages/build-only.txt) and
# are gone again after the shell build.
for p in $(sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' "${repo_dir}/packages/build-only.txt"); do
    if rpm -q --quiet "${p}"; then echo "FAIL  build-only package still installed: ${p}"; fail=1; fi
done
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fail=1; fi; }
# Mango: the build seeds no ~/.config/mango, in /etc/skel or for the tester;
# perihelion-session writes it at the first login. Give the tester that
# first login now, through the session itself (a stand-in mango: the real
# one needs a display), so every check of ~/.config/mango below sees what
# a new user gets. The radius comes from the session's real NVIDIA check
# (/proc/driver/nvidia/version): a container has no proprietary driver, so
# 12 is expected here; the NVIDIA branch is checked with a stand-in driver
# file for the newcomer further down.
if [[ "${flavor}" == mango ]]; then
    check test ! -e /etc/skel/.config/mango
    check test ! -e /home/tester/.config/mango
    expected_radius=12
    [[ -r /proc/driver/nvidia/version ]] && expected_radius=0
    mkdir -p /tmp/stub-mango
    # shellcheck disable=SC2016  # expands when the stub runs
    printf '#!/bin/sh\necho "$*" >> "$HOME/mango-ran"\n' > /tmp/stub-mango/mango
    chmod 755 /tmp/stub-mango/mango
    # session_login USER [VAR=VALUE...]: one login through perihelion-session
    session_login() {
        local u=$1
        shift
        runuser -u "${u}" -- env -i HOME="/home/${u}" USER="${u}" PATH=/tmp/stub-mango:/usr/bin:/bin "$@" perihelion-session
    }
    check session_login tester
    check test -s /home/tester/mango-ran
    rm -f /home/tester/mango-ran
fi
check test -x /usr/libexec/strata/strata
check grep -q 'inode/directory=io.github.lgse.Strata.desktop' /etc/xdg/mimeapps.list
# Strata's "Extract here" / "Extract to…" for .tar.xz, .tar.bz2 and .tar.zst:
# the wrapper copies the two actions into a new home once (and not again after
# the user deletes one), and the program behind them unpacks real archives
# without ever replacing anything.
extract_ok() {
    local h t out
    h=$(mktemp -d) t=$(mktemp -d)
    HOME=${h} XDG_CONFIG_HOME= XDG_STATE_HOME= strata --version >/dev/null || return 1
    grep -qx 'program = "/usr/libexec/perihelion-extract"' "${h}/.config/strata/actions/perihelion-extract/action.toml" || return 1
    grep -qx 'name = "Extract to…"' "${h}/.config/strata/actions/perihelion-extract-to/action.toml" || return 1
    rm -rf "${h}/.config/strata/actions/perihelion-extract"
    HOME=${h} XDG_CONFIG_HOME= XDG_STATE_HOME= strata --version >/dev/null || return 1
    [[ ! -e ${h}/.config/strata/actions/perihelion-extract ]] || { echo "a deleted action came back"; return 1; }
    mkdir -p "${t}/src/Theme/sub" && echo hi > "${t}/src/Theme/sub/a" && echo 2 > "${t}/src/b"
    tar -C "${t}/src" -cJf "${t}/Theme.tar.xz" Theme
    tar -C "${t}/src" --zstd -cf "${t}/two things.tar.zst" Theme b
    tar -C "${t}/src" -cjf "${t}/x.tbz2" b
    /usr/libexec/perihelion-extract "${t}/Theme.tar.xz" && /usr/libexec/perihelion-extract "${t}/Theme.tar.xz" || return 1
    /usr/libexec/perihelion-extract "${t}/two things.tar.zst" && /usr/libexec/perihelion-extract "${t}/x.tbz2" || return 1
    [[ -f ${t}/Theme/sub/a && -f "${t}/Theme (2)/sub/a" && -f "${t}/two things/b" && -f ${t}/b ]] || { ls -la "${t}"; return 1; }
    echo junk > "${t}/bad.tar.xz"
    if /usr/libexec/perihelion-extract "${t}/bad.tar.xz" 2>/dev/null; then echo "a broken archive reported success"; return 1; fi
    out=$(find "${t}" -maxdepth 1 -name '.extract-*')
    [[ -z ${out} ]] || { echo "work folder left behind: ${out}"; return 1; }
    rm -rf "${h}" "${t}"
}
check extract_ok
check rpm -q tar xz bzip2 zstd zenity
check grep -qx 'install_weak_deps=False' /etc/dnf/dnf.conf
check grep -q "PERIHELION_FLAVOR=${flavor}" /usr/share/perihelion/release
check test -L /etc/systemd/system/display-manager.service
# Every PAM module the PAM configuration requires must exist (a missing
# pam_systemd.so left the login screen without a seat). Lines starting with
# "-" are optional by design and may name absent modules.
while read -r module; do
    check test -f "/usr/lib64/security/${module}"
done < <(grep -hE '^[[:space:]]*[a-z]' /etc/pam.d/* | grep -oE 'pam_[a-z0-9_]+\.so' | sort -u)
has_en_utf8_locale() { locale -a 2>/dev/null | grep -qi '^en_US\.utf8$'; }
check has_en_utf8_locale
# 64-bit graphics drivers; Steam (and its 32-bit drivers) is not preinstalled
check rpm -q mesa-dri-drivers.x86_64 mesa-vulkan-drivers.x86_64 vulkan-loader.x86_64
check_absent() { ! rpm -q "$1" >/dev/null 2>&1; }
check check_absent steam
# Building from source: clone a repo and compile and link a C and C++ program
check rpm -q git gcc gcc-c++ make cmake meson ninja-build pkgconf-pkg-config autoconf automake libtool patch
build_ok() {
    local d
    d=$(mktemp -d)
    printf '#include <stdio.h>\nint main(void){puts("ok");return 0;}\n' > "${d}/t.c"
    printf '#include <iostream>\nint main(){std::cout<<"ok\\n";}\n' > "${d}/t.cpp"
    printf 'all:\n\tgcc -o t t.c\n\tg++ -o tpp t.cpp\n' > "${d}/Makefile"
    git init -q "${d}/repo" && git clone -q "${d}/repo" "${d}/clone" 2>/dev/null &&
        make -s -C "${d}" && [[ "$("${d}/t")" == ok && "$("${d}/tpp")" == ok ]]
    local rc=$?
    rm -rf "${d}"
    return "${rc}"
}
check build_ok
check rpm -q dconf cracklib-dicts nano
# systemd-udev's update scriptlet needs systemd-portabled.service to exist
# (no "Unit systemd-portabled.service not found" on every dnf update), and
# systemd-container, which brings it, must stay inert: nothing it ships is
# enabled to start at boot.
portabled_ok() {
    local unit=/usr/lib/systemd/system/systemd-portabled.service u state
    if [[ ! -f ${unit} ]]; then
        echo "no ${unit}; it would come from: $(dnf5 -q provides "${unit}" 2>/dev/null | head -n 1)"
        return 1
    fi
    echo "systemd-portabled.service is owned by $(rpm -qf --qf '%{NAME}\n' "${unit}")"
    rpm -qf "${unit}" | grep -q '^systemd-container-' || return 1
    for u in $(rpm -ql systemd-container | grep -E '^/usr/lib/systemd/system/[^/]+\.(service|socket|timer)$' | xargs -n 1 basename); do
        state=$(systemctl is-enabled "${u}" 2>/dev/null || true)
        if [[ ${state} == enabled ]]; then echo "${u} is enabled at boot"; return 1; fi
    done
}
check portabled_ok
check rpm -q fastfetch lm_sensors nethogs
check grep -q '"format": "Perihelion Linux {arch}"' /usr/share/perihelion/fastfetch/config.jsonc
os_name_ok() {
    local out  # captured first: grep -q closing the pipe early would fail it under pipefail
    out=$(fastfetch --config /usr/share/perihelion/fastfetch/config.jsonc --logo none --pipe 2>/dev/null)
    [[ "${out}" == *"Perihelion Linux x86_64"* ]]
}
check os_name_ok
check grep -qx "color-scheme='prefer-dark'" /etc/dconf/db/local.d/00-perihelion
# Wine 11.21 (Kron4ek, WoW64) and winetricks, every flavor; NTSYNC set up
check test -x /opt/wine/bin/wine
check grep -qx 'wine-11.21-staging-amd64-wow64' /opt/wine/PERIHELION_BUILD
wine_ok() { [[ "$(readlink /usr/local/bin/wine)" == /opt/wine/bin/wine ]] && /usr/local/bin/wine --version | grep -q '^wine-11.21'; }
check wine_ok
check bash -n /usr/local/bin/winetricks
check grep -qx 'WINETRICKS_VERSION=20260125' /usr/local/bin/winetricks
check grep -qx ntsync /etc/modules-load.d/ntsync.conf
# The login screen follows the desktop (perihelion-greeter-sync)
greeter_ok() {
    local d=/usr/local/share/perihelion/greeter
    [[ "$(stat -c '%a %G' "${d}")" == "2775 wheel" ]] &&
        [[ "$(readlink /usr/share/sddm/themes/pixie/theme.conf.user)" == "${d}/theme.conf.user" ]] &&
        grep -qx 'ConfigFile=theme.conf' /usr/share/sddm/themes/pixie/metadata.desktop &&
        perihelion-greeter-sync --color '#24273a' --bg '#24273a' --text '#cad3f5' --accent '#8aadf4' &&
        grep -qx 'accentColor=#8aadf4' "${d}/theme.conf.user" && rm -f "${d}"/theme.conf.user "${d}"/background.*
}
check greeter_ok
check grep -qx 'backgroundColor=#24273A' /usr/share/sddm/themes/pixie/theme.conf
check grep -q 'KERNEL=="ntsync"' /etc/udev/rules.d/60-ntsync.rules
check rpm -q zenity cabextract unzip mpv exfatprogs ntfs-3g gvfs-mtp google-noto-sans-cjk-vf-fonts gstreamer1-plugins-good gamemode mangohud
# Look: Adwaita icons (the default theme), Bibata cursor 24 px, DejaVu Sans
# Mono 11 pt. Numix is not in the image at all.
check test -f /usr/share/icons/Adwaita/index.theme
no_numix_ok() { ! compgen -G '/usr/share/icons/Numix*' >/dev/null && ! grep -rqi numix /usr/share/perihelion/gtk /usr/share/perihelion/qt6ct /etc/dconf/db/local.d /home/tester/.config/gtk-3.0 /home/tester/.config/gtk-4.0 /home/tester/.config/qt6ct; }
check no_numix_ok
check rpm -q qt6ct dejavu-lgc-sans-fonts imv cava
check test -f /usr/share/qt6ct/colors/Catppuccin-Macchiato.conf
check grep -qx 'color_scheme_path=/usr/share/qt6ct/colors/Catppuccin-Macchiato.conf' /home/tester/.config/qt6ct/qt6ct.conf
check grep -qx 'image/png=imv.desktop;' /etc/xdg/mimeapps.list
check grep -qx "gradient_color_2 = '#f5bde6'" /home/tester/.config/cava/config
term_cava_ok() { ! timeout 5 cava -p /home/tester/.config/cava/config 2>&1 </dev/null | head -c 2000 | grep -qiE 'loading config|built without'; }
check term_cava_ok
check grep -qx 'icon_theme=Adwaita' /home/tester/.config/qt6ct/qt6ct.conf
check rpm -q bibata-cursor-theme dejavu-sans-mono-fonts
check test -d /usr/share/icons/Bibata-Modern-Classic/cursors
check grep -qx 'font_family DejaVu Sans Mono' /etc/xdg/kitty/kitty.conf
check grep -qx 'font_size 11.0' /etc/xdg/kitty/kitty.conf
dejavu_ok() { fc-match 'DejaVu Sans Mono' | grep -q '^DejaVuSansMono\.ttf'; }
check dejavu_ok
check grep -qx 'gtk-cursor-theme-name=Bibata-Modern-Classic' /home/tester/.config/gtk-3.0/settings.ini
check grep -qx 'gtk-icon-theme-name=Adwaita' /home/tester/.config/gtk-4.0/settings.ini
check grep -qx 'gtk-icon-theme-name=Adwaita' /home/tester/.config/gtk-3.0/settings.ini
check grep -qx 'CursorTheme=Bibata-Modern-Classic' /etc/sddm.conf.d/10-perihelion.conf
dconf_ok() { [[ "$(dconf read /org/gnome/desktop/interface/cursor-theme 2>/dev/null)" == "'Bibata-Modern-Classic'" && "$(dconf read /org/gnome/desktop/interface/icon-theme 2>/dev/null)" == "'Adwaita'" ]]; }
check dconf_ok
# kitty: Catppuccin Macchiato in every flavor
check grep -qx 'background              #24273A' /etc/xdg/kitty/kitty.conf
check grep -qx 'color4  #8AADF4' /etc/xdg/kitty/kitty.conf
# Shared helpers (every flavor)
# perihelion-wallpapers' imports work (no display needed for this)
wallpapers_imports_ok() { python3 -c 'import gi; gi.require_version("Gtk", "4.0"); gi.require_version("GdkPixbuf", "2.0"); from gi.repository import Gtk, GdkPixbuf'; }
check wallpapers_imports_ok
wallpapers_parses() { python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' /usr/bin/perihelion-wallpapers; }
check wallpapers_parses
for helper in perihelion-power-menu perihelion-wallpaper-picker perihelion-keys perihelion-glass perihelion-wallpapers perihelion-launcher; do
    check test -x "/usr/bin/${helper}"
done
# Super+D opens fuzzel with the icon theme the dock, drawer, GTK and Qt use.
# Run for real against a scratch home and a stand-in fuzzel that prints its
# arguments: the default theme first, then a theme picked in Settings
# (gsettings unset here, so the GTK file decides).
check bash -n /usr/bin/perihelion-launcher
launcher_theme_ok() {
    local h=/tmp/ltest
    rm -rf "${h}" && mkdir -p "${h}/bin" "${h}/.config/gtk-3.0" "${h}/.local/share/icons/Picked-dark"
    printf '#!/bin/sh\necho "$@"\n' > "${h}/bin/fuzzel" && chmod +x "${h}/bin/fuzzel"
    printf '[Icon Theme]\nName=Picked Dark\n' > "${h}/.local/share/icons/Picked-dark/index.theme"
    local run=(env -i HOME="${h}" PATH="${h}/bin:/usr/bin:/bin" GSETTINGS_BACKEND=memory)
    "${run[@]}" perihelion-launcher | grep -qx -- '--icon-theme=Adwaita' || { echo "default theme not used"; return 1; }
    printf '[Settings]\ngtk-icon-theme-name=Picked Dark\n' > "${h}/.config/gtk-3.0/settings.ini"
    "${run[@]}" perihelion-launcher --dmenu | grep -qx -- '--icon-theme=Picked-dark --dmenu' || { echo "picked theme not used"; return 1; }
}
check launcher_theme_ok
case "${flavor}" in
    mango)    check grep -rqx 'bind=SUPER,d,spawn,perihelion-launcher' /home/tester/.config/mango/ ;;
esac
check rpm -q playerctl gtk-layer-shell
check rpm -q flatpak
flathub_configured() { flatpak remotes --system --columns=name | grep -qx flathub; }
check flathub_configured
check test -f /var/lib/perihelion/flathub-added
check test -L /etc/systemd/system/multi-user.target.wants/perihelion-flathub.service
check test -x /usr/libexec/perihelion-auto-timezone
# GTK sees Perihelion-installed icons only through the rebuilt hicolor cache
check grep -aq 'io.github.lgse.Strata' /usr/share/icons/hicolor/icon-theme.cache
check rpm -q chrony
check test -L /etc/systemd/system/multi-user.target.wants/chronyd.service
check grep -qx UTC /etc/adjtime
check test -L /etc/systemd/system/multi-user.target.wants/perihelion-auto-timezone.service
check bash -n /usr/bin/perihelion-doctor
check test -f /home/tester/.config/fastfetch/config.jsonc
fastfetch_config_ok() { fastfetch --config /home/tester/.config/fastfetch/config.jsonc --pipe >/dev/null 2>/tmp/ff.err && ! grep -qi error /tmp/ff.err; }
check fastfetch_config_ok
# CPU/GPU lines must not end in an empty "@  GHz" (field numbers that
# don't exist in this fastfetch version)
cpu_gpu_ok() { ! fastfetch --config /home/tester/.config/fastfetch/config.jsonc --pipe 2>/dev/null | grep -q '@  GHz'; }
check cpu_gpu_ok
check perihelion-os-age
check bash -n /etc/profile.d/perihelion-fastfetch.sh
# --- The login screen --------------------------------------------------------
# What the installer itself checks last (build/lib.sh): default target,
# SDDM enabled and owning tty1, Xorg + drivers, PAM, theme, session.
check bash -c 'source "${PERIHELION_SRC}/build/lib.sh" && verify_boot_to_login'
check rpm -q sddm sddm-wayland-generic weston qt6-qtwayland qt6-qtdeclarative \
    xorg-x11-server-Xorg xorg-x11-drv-libinput xcb-util-cursor mesa-libEGL mesa-libgbm
check grep -q '^Current=pixie' /etc/sddm.conf.d/10-perihelion.conf
check grep -qx 'DefaultSession=perihelion.desktop' /etc/sddm.conf.d/10-perihelion.conf
check grep -qx 'DisplayServer=x11' /etc/sddm.conf.d/15-perihelion-display-server.conf
check test -f /usr/share/sddm/themes/pixie/Main.qml
check grep -q 'Session=perihelion.desktop' /usr/libexec/perihelion-system-settings
# The greeter itself, with the real Pixie theme, as SDDM starts it: on an X
# server (Xvfb stands in for Xorg; same Qt X11 plugin and libraries), and on
# Weston's kiosk shell (headless). It must keep running (timeout ends it)
# without a missing QML module, platform plugin or component. A theme that
# can't load leaves a login screen that never appears.
greeter_bin=$(compgen -G '/usr/bin/sddm-greeter*' | head -n 1 || true)
greeter_log=/tmp/greeter-test.log
# greeter_run ENV...: runs the greeter in test mode as the tester for 12 s
greeter_run() {
    local rc
    install -d -m 0700 -o tester -g tester /tmp/xdg-greeter
    runuser -u tester -- env -i HOME=/home/tester PATH=/usr/bin:/bin XDG_RUNTIME_DIR=/tmp/xdg-greeter "$@" \
        timeout 12 "${greeter_bin}" --test-mode --theme /usr/share/sddm/themes/pixie > "${greeter_log}" 2>&1
    rc=$?
    tail -n 15 "${greeter_log}" | sed 's/^/      /'
    [[ ${rc} -eq 124 ]] || { echo "      greeter exited with ${rc} instead of running"; return 1; }
    ! grep -qiE 'is not installed|could not load the qt platform plugin|failed to load component|is unavailable|no such file or directory.*\.qml' "${greeter_log}"
}
greeter_x11_ok() {
    local xpid rc
    [[ -n "${greeter_bin}" ]] || { echo "      no sddm-greeter"; return 1; }
    dnf5 install -y -q --setopt=install_weak_deps=False xorg-x11-server-Xvfb >/dev/null || return 1
    Xvfb :7 -screen 0 1920x1080x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
    xpid=$!
    sleep 2
    greeter_run DISPLAY=:7 QT_QPA_PLATFORM=xcb
    rc=$?
    kill "${xpid}" 2>/dev/null; wait "${xpid}" 2>/dev/null
    return "${rc}"
}
greeter_wayland_ok() {
    local wpid rc
    [[ -n "${greeter_bin}" ]] || return 1
    install -d -m 0700 -o tester -g tester /tmp/xdg-greeter
    runuser -u tester -- env -i HOME=/home/tester PATH=/usr/bin:/bin XDG_RUNTIME_DIR=/tmp/xdg-greeter \
        weston --backend=headless --shell=kiosk --socket=wl-greeter --width=1920 --height=1080 >/tmp/weston.log 2>&1 &
    wpid=$!
    sleep 3
    kill -0 "${wpid}" 2>/dev/null || { sed 's/^/      /' /tmp/weston.log | tail -n 20; return 1; }
    greeter_run WAYLAND_DISPLAY=wl-greeter QT_QPA_PLATFORM=wayland QT_WAYLAND_SHELL_INTEGRATION=xdg-shell
    rc=$?
    kill "${wpid}" 2>/dev/null; wait "${wpid}" 2>/dev/null
    return "${rc}"
}
check greeter_x11_ok
if greeter_wayland_ok; then echo "  ok    greeter_wayland_ok"; else echo "  WARN  greeter_wayland_ok (the Weston fallback; not fatal)"; fi
# The watchdog that keeps the machine from ending at a text console:
# stand-ins for pgrep/systemctl/loginctl, a few seconds instead of a minute.
watchdog_ok() {
    local d=/tmp/wd rc
    # wd_case GREETER_AT_START GREETER_AFTER_RESTART: runs the watchdog once
    wd_case() {
        rm -rf "${d}"; mkdir -p "${d}/bin" "${d}/conf" "${d}/issue" "${d}/state"
        printf '#!/bin/sh\ncat "%s/greeter" 2>/dev/null\n' "${d}" > "${d}/bin/pgrep"
        printf '#!/bin/sh\necho "$*" >> "%s/calls"\n[ "$*" = "restart sddm.service" ] && [ -n "%s" ] && echo %s > "%s/greeter"\nexit 0\n' \
            "${d}" "$2" "$2" "${d}" > "${d}/bin/systemctl"
        printf '#!/bin/sh\nexit 0\n' > "${d}/bin/loginctl"
        printf '#!/bin/sh\necho log\n' > "${d}/bin/journalctl"
        printf '#!/bin/sh\nexit 0\n' > "${d}/bin/chvt"
        chmod 755 "${d}"/bin/*
        [[ -z "$1" ]] || echo "$1" > "${d}/greeter"
        PERIHELION_SDDM_CONF_D="${d}/conf" /usr/libexec/perihelion-greeter-mode x11
        PATH="${d}/bin:${PATH}" PERIHELION_SDDM_CONF_D="${d}/conf" PERIHELION_GREETER_WAIT=4 PERIHELION_GREETER_STABLE=1 \
            PERIHELION_GREETER_STATE="${d}/state" PERIHELION_ISSUE_DIR="${d}/issue" \
            /usr/libexec/perihelion-greeter-watchdog > "${d}/out" 2>&1
    }
    mode() { PERIHELION_SDDM_CONF_D="${d}/conf" /usr/libexec/perihelion-greeter-mode; }
    # The login screen is up: nothing changes
    wd_case 111 "" || { cat "${d}/out"; return 1; }
    [[ "$(mode)" == x11 && ! -e "${d}/calls" ]] || { echo "      up: changed something"; return 1; }
    # Xorg fails, Weston works: switched to wayland and kept
    wd_case "" 222 || { cat "${d}/out"; return 1; }
    [[ "$(mode)" == wayland ]] && grep -qx 'restart sddm.service' "${d}/calls" ||
        { echo "      fallback: not switched"; cat "${d}/out"; return 1; }
    # Neither works: text login on tty1 with a note, x11 again for next boot
    wd_case "" "" && { echo "      neither: reported success"; return 1; }
    rc=0
    [[ "$(mode)" == x11 ]] || rc=1
    grep -qx 'stop sddm.service' "${d}/calls" && grep -qx 'start getty@tty1.service' "${d}/calls" || rc=1
    grep -q 'login screen did not start' "${d}/issue/50-perihelion-login-screen.issue" || rc=1
    (( rc == 0 )) || { echo "      neither: no text login"; cat "${d}/out" "${d}/calls"; }
    rm -rf "${d}"
    return "${rc}"
}
check watchdog_ok
check test -x /usr/bin/perihelion-doctor
# The default wallpaper: the image DEFAULT names, credited, on the login
# screen, and every new user's own setting (the lock screen and the cards'
# glass read only that). Each image is linked into ~/Pictures/Wallpapers for
# the app drawer, which also downloads into that folder: a real one, the
# user's own.
walls=/usr/share/backgrounds/perihelion
wall_name=$(cat "${repo_dir}/branding/wallpapers/DEFAULT")
check test "$(readlink "${walls}/default.png")" = "${wall_name}"
check cmp "${repo_dir}/branding/wallpapers/${wall_name}" "${walls}/default.png"
check cmp "${walls}/default.png" /usr/share/sddm/themes/pixie/assets/background.png
check grep -qxF "[${wall_name}]" "${walls}/CREDITS"
for h in /etc/skel /home/tester; do
    check grep -qx "image ${walls}/default.png" "${h}/.config/perihelion/wallpaper"
    check test "$(readlink "${h}/Pictures/Wallpapers/${wall_name}")" = "${walls}/${wall_name}"
done
check runuser -u tester -- test -w /home/tester/Pictures/Wallpapers -a -w /home/tester/.config/perihelion
# Every format decoder the desktop uses must read it (swaybg, the theme, the
# lock screen and the picker all go through GdkPixbuf).
wall_decodes() { python3 -c 'import sys, gi; gi.require_version("GdkPixbuf", "2.0"); from gi.repository import GdkPixbuf; p = GdkPixbuf.Pixbuf.new_from_file(sys.argv[1]); print("     ", p.get_width(), "x", p.get_height())' "${walls}/default.png"; }
check wall_decodes
# What Settings > Sound and Bluetooth run, and the speaker test's sounds
check rpm -q pipewire-utils pulseaudio-utils wireplumber bluez util-linux sound-theme-freedesktop rtkit
for tool in pw-top pw-metadata pw-cli pw-play pactl wpctl bluetoothctl rfkill; do
    check command -v "${tool}"
done
for side in left right; do
    check test -f "/usr/share/sounds/freedesktop/stereo/audio-channel-front-${side}.oga"
done
# Firmware other people's hardware needs: AMD graphics, Realtek wired network,
# AMD and Intel CPU microcode, and Wi-Fi/Bluetooth from the hardware-support group
check rpm -q linux-firmware amd-gpu-firmware amd-ucode-firmware microcode_ctl intel-gpu-firmware nvidia-gpu-firmware \
    realtek-firmware mt7xxx-firmware atheros-firmware brcmfmac-firmware iwlwifi-mvm-firmware iwlwifi-mld-firmware iwlbluetooth-firmware
has_firmware() { compgen -G "/usr/lib/firmware/$1/*" >/dev/null; }
for d in amdgpu rtl_nic amd-ucode intel-ucode; do
    check has_firmware "${d}"
done
case "${flavor}" in
    mango)
        check test -f /home/tester/.config/mango/config.conf
        check test -f /home/tester/.config/mango/cfg/keybinds.conf
        check grep -qx 'source=./cfg/appearance.conf' /home/tester/.config/mango/config.conf
        check test -x /usr/bin/perihelion-bar
        check test -f /home/tester/.config/perihelionbar/config.json
        check test -f "$(sed -n 's/.*"font_path": "\([^"]*\)".*/\1/p' /home/tester/.config/perihelionbar/config.json)"
        check grep -q '/JetBrainsMonoNerdFont-Regular.ttf"' /home/tester/.config/perihelionbar/config.json
        check ldd /usr/bin/perihelion-bar
        check test -x /usr/bin/perihelion-power-menu
        check test -x /usr/bin/appdrawer
        check test -x /usr/bin/perihelion-shell
        check ldd /usr/bin/perihelion-shell
        check test -f /home/tester/.config/perihelionbar/shell.json
        check test -f /home/tester/.config/perihelionbar/matugen.json
        # Fresh install: only the clock card is on (it keeps perihelion-shell,
        # and the Alt+W overview, running); every other card is off until
        # switched on; see-through cards when switched on
        minimal_widgets_ok() { local w; ! grep -qx clock /home/tester/.config/perihelionbar/widgets-disabled || { echo "widget clock is off"; return 1; }; for w in weather calendar media system note1 icons fastfetch processes network user; do grep -qx "${w}" /home/tester/.config/perihelionbar/widgets-disabled || { echo "widget ${w} is on"; return 1; }; done; }
        check minimal_widgets_ok
        check grep -q '"card_bg_opacity": 25' /home/tester/.config/perihelionbar/shell.json
        check test -x /usr/bin/perihelion-settings
        check ldd /usr/bin/perihelion-settings
        # Built from a shell that has the Sound and Bluetooth pages
        check grep -aq 'audio-channel-front-left.oga' /usr/bin/perihelion-settings
        check grep -aq 'NoInputNoOutput' /usr/bin/perihelion-settings
        check grep -qx 'Name=Perihelion Settings' /usr/share/applications/perihelion-settings.desktop
        check grep -aq 'perihelion-settings' /usr/share/icons/hicolor/icon-theme.cache
        # The solar-gear Settings icon: PNGs at every size under the icon
        # name and the window's app ID, and no scalable cog left to win a
        # lookup. Its pixels: a dark gear around a bright core (not the old
        # blue cog), checked at 48 px.
        settings_icon_ok() {
            ! compgen -G '/usr/share/icons/hicolor/scalable/apps/perihelion-settings*' >/dev/null &&
            ! compgen -G '/usr/share/icons/hicolor/scalable/apps/io.github.ciphervlt.perihelion.Settings*' >/dev/null &&
            python3 - <<'PY'
import gi
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf
for s in (16, 22, 24, 32, 48, 64, 96, 128, 256, 512):
    for n in ("perihelion-settings", "io.github.ciphervlt.perihelion.Settings"):
        p = GdkPixbuf.Pixbuf.new_from_file(f"/usr/share/icons/hicolor/{s}x{s}/apps/{n}.png")
        assert (p.get_width(), p.get_height()) == (s, s), (n, s)
p = GdkPixbuf.Pixbuf.new_from_file("/usr/share/icons/hicolor/48x48/apps/perihelion-settings.png")
px, n, rs = p.get_pixels(), p.get_n_channels(), p.get_rowstride()
def at(x, y):
    o = y * rs + x * n
    return px[o], px[o + 1], px[o + 2]
r, g, b = at(24, 24)  # the sun at the centre: warm and bright
assert r > 200 and g > 150 and b < r, ("centre", r, g, b)
blue = sum(1 for y in range(48) for x in range(48) if at(x, y)[2] > 150 and at(x, y)[2] > at(x, y)[0] + 60)
assert blue < 20, ("blue cog pixels", blue)
PY
        }
        check settings_icon_ok
        check test ! -e /usr/bin/perihelionbar
        check rpm -q gtk4 libadwaita
        check grep -rqx 'bind=ALT,w,spawn,perihelion-shell overview toggle' /home/tester/.config/mango/
        # Super+I opens Glance, and nothing else claims Super+I.
        check grep -rqx 'bind=SUPER,i,spawn,perihelion-shell glance toggle' /home/tester/.config/mango/
        glance_bind_once() { [ "$(grep -rhiE '^bind[a-z]*=SUPER,i,' /home/tester/.config/mango/ | wc -l)" = 1 ]; }
        check glance_bind_once
        check grep -rqx 'bind=SUPER,g,spawn,perihelion-glass' /home/tester/.config/mango/
        # One autostart line: perihelion-session-start starts every piece once.
        check grep -qx 'exec_once=perihelion-session-start' /home/tester/.config/mango/cfg/autostart.conf
        one_exec_once() { [ "$(grep -rh '^exec_once=' /home/tester/.config/mango/ | wc -l)" = 1 ]; }
        check one_exec_once
        check bash -n /usr/bin/perihelion-bar-start
        check bash -n /usr/bin/perihelion-session
        check bash -n /usr/bin/perihelion-session-start
        check test -x /usr/libexec/polkit-mate-authentication-agent-1
        session_programs_ok() {
            local p missing=0
            for p in dbus-update-activation-environment mako perihelion-wallpaper perihelion-bar-start perihelion-shell \
                appdrawer swayidle perihelion-nightlight flock setsid pgrep busctl; do
                command -v "${p}" >/dev/null || { echo "      not installed: ${p}"; missing=1; }
            done
            return "${missing}"
        }
        check session_programs_ok
        # The login session: "Perihelion (MangoWM)", preselected; the stock one stays.
        check grep -qx 'Exec=/usr/bin/perihelion-session' /usr/share/wayland-sessions/perihelion.desktop
        check grep -qx 'Name=Perihelion (MangoWM)' /usr/share/wayland-sessions/perihelion.desktop
        check test -f /usr/share/wayland-sessions/mango.desktop
        check grep -qx 'Session=/usr/share/wayland-sessions/perihelion.desktop' /var/lib/sddm/state.conf
        sddm_owns_state() { [ "$(stat -c %U /var/lib/sddm/state.conf)" = sddm ]; }
        check sddm_owns_state
        # A user created after the install, on a machine with NVIDIA's
        # proprietary driver (a stand-in driver file): /etc/skel gives the
        # account no Mango config, the first login through the session
        # writes it, and with that driver the corners stay square, so the
        # copy is the shipped defaults byte for byte.
        useradd -m newcomer
        check test ! -e /home/newcomer/.config/mango
        printf 'NVRM version: stand-in\n' > /tmp/stub-nvidia-version
        chmod 644 /tmp/stub-nvidia-version
        first_login() { session_login newcomer NVIDIA_DRIVER_FILE=/tmp/stub-nvidia-version; }
        check first_login
        check test -s /home/newcomer/mango-ran
        check grep -qx 'border_radius=0' /home/newcomer/.config/mango/cfg/appearance.conf
        check diff -r /usr/share/perihelion/mango /home/newcomer/.config/mango
        check mango -p -c /home/newcomer/.config/mango/config.conf
        mango_hash() { find /home/newcomer/.config/mango -type f -print0 | sort -z | xargs -0 sha256sum; }
        before=$(mango_hash)
        check first_login
        second_login_same() { [ "$(mango_hash)" = "${before}" ]; }
        check second_login_same
        owned_by_newcomer() { [ -z "$(find /home/newcomer/.config/mango ! -user newcomer)" ]; }
        check owned_by_newcomer
        userdel -r newcomer 2>/dev/null || true
        check bash -n /usr/bin/perihelion-weather
        # Live weather (Open-Meteo); reported, not fatal, so an outage can't block a build
        mkdir -p /tmp/wtest/.config/perihelionbar && echo "DeSoto, TX" > /tmp/wtest/.config/perihelionbar/weather-location
        if w=$(HOME=/tmp/wtest perihelion-weather 2>&1) && [[ $(tr -cd '|' <<<"${w}" | wc -c) -eq 6 ]]; then
            echo "  ok    perihelion-weather: ${w}"
        else
            echo "  WARN  perihelion-weather: ${w}"
        fi
        # Catppuccin theming from the wallpaper, run for real in a scratch home
        # seeded like the tester's (reads images through GdkPixbuf)
        check test -x /usr/bin/perihelion-theme
        check test -x /usr/bin/perihelionbar-matugen
        check grep -rqx 'source_optional=~/.config/mango/colors.conf' /home/tester/.config/mango/
        rm -rf /tmp/ttest && mkdir -p /tmp/ttest && cp -a /home/tester/.config /tmp/ttest/
        theme_ok() {
            local img=/usr/share/icons/hicolor/512x512/apps/perihelion-settings.png
            [[ -f /usr/share/backgrounds/perihelion/default.png ]] && img=/usr/share/backgrounds/perihelion/default.png
            HOME=/tmp/ttest XDG_CONFIG_HOME=/tmp/ttest/.config XDG_CACHE_HOME=/tmp/ttest/.cache \
                perihelion-theme --force "${img}" &&
                grep -q '"matrix_color"' /tmp/ttest/.config/perihelionbar/matugen.json &&
                grep -q '"popup_bg_color"' /tmp/ttest/.config/perihelionbar/matugen.json &&
                grep -q '^# perihelion-theme' /tmp/ttest/.config/fuzzel/fuzzel.ini &&
                grep -q '^focus_color=0x' /tmp/ttest/.config/mango/colors.conf &&
                grep -q '^background ' /tmp/ttest/.config/kitty/perihelion-colors.conf
        }
        check theme_ok
        # A first login's colors: the tester's seeded setting alone (no image
        # named), as perihelion-wallpaper runs perihelion-theme at login. The
        # shipped colors must give way to the wallpaper's.
        first_colors_ok() {
            local h=/tmp/firsttheme out
            rm -rf "${h}" && mkdir -p "${h}" && cp -a /home/tester/.config "${h}/"
            out=$(env -i HOME="${h}" PATH=/usr/bin:/bin LANG=C.UTF-8 PERIHELION_THEME_SANDBOX="${h}/sandbox.log" perihelion-theme 2>&1) || { echo "${out}"; return 1; }
            echo "      ${out}"
            [[ "${out}" != *"could not read"* ]] || return 1
            ! cmp -s "${h}/.config/perihelionbar/matugen.json" /usr/share/perihelion/perihelionbar/matugen.json &&
                grep -q '^focus_color=0x' "${h}/.config/mango/colors.conf"
        }
        check first_colors_ok
        # Shipped palettes (Event Horizon's themes) are installed and usable
        check test -f /usr/share/perihelion/palettes/NOTICE.md
        palettes_ok() {
            local n
            n=$(perihelion-theme --list-palettes --all | wc -l)
            (( n > 250 )) && ! perihelion-theme --list-palettes --all | grep -qi monokai &&
                HOME=/tmp/ttest XDG_CONFIG_HOME=/tmp/ttest/.config XDG_CACHE_HOME=/tmp/ttest/.cache \
                    perihelion-theme --force --palette google/tokyo-night --color '#335577' | grep -q 'Tokyo Night'
        }
        check palettes_ok
        # Window glass: frosted GTK 3/4 styles from the same run, imported by
        # the gtk.css stub, corners matching Mango's border_radius
        check grep -q -- '--window-bg-color: rgba(' /tmp/ttest/.config/gtk-4.0/perihelion-glass.css
        check grep -q 'window.background' /tmp/ttest/.config/gtk-3.0/perihelion-glass.css
        check grep -qx '@import url("perihelion-glass.css");' /tmp/ttest/.config/gtk-4.0/gtk.css
        # Corners: the image ships 0 (the NVIDIA-safe value); the tester's
        # first login above wrote the radius for this machine, and that is
        # the only line of their copy that differs from the shipped one.
        check grep -qx 'border_radius=0' /usr/share/perihelion/mango/cfg/appearance.conf
        check grep -qx "border_radius=${expected_radius}" /home/tester/.config/mango/cfg/appearance.conf
        only_radius_differs() { sed "s/^border_radius=0\$/border_radius=${expected_radius}/" /usr/share/perihelion/mango/cfg/appearance.conf | cmp -s - /home/tester/.config/mango/cfg/appearance.conf; }
        check only_radius_differs
        check grep -rqx 'blur_params_num_passes=4' /home/tester/.config/mango/
        check grep -rqx 'blur_params_contrast=1.15' /home/tester/.config/mango/
        check grep -q 'perihelion-theme --force --glass' /usr/bin/perihelion-glass
        check command -v matugen
        material_ok() {
            local img=/usr/share/icons/hicolor/512x512/apps/perihelion-settings.png
            [[ -f /usr/share/backgrounds/perihelion/default.png ]] && img=/usr/share/backgrounds/perihelion/default.png
            HOME=/tmp/ttest XDG_CONFIG_HOME=/tmp/ttest/.config XDG_CACHE_HOME=/tmp/ttest/.cache \
                perihelion-theme --force --style material --color '#8839ef' | grep -q 'Material You' &&
                grep -q '^color3 ' /tmp/ttest/.config/kitty/perihelion-colors.conf
        }
        check material_ok
        check grep -q '^theme\[main_bg\]="#' /tmp/ttest/.config/btop/themes/perihelion.theme
        check grep -qx 'color_theme = "perihelion"' /home/tester/.config/btop/btop.conf
        check grep -q "^; perihelion-theme" /tmp/ttest/.config/cava/config
        check grep -qxE 'red|yellow|green|cyan|blue|magenta|white' /tmp/ttest/.config/perihelion/cmatrix-color
        check bash -n /usr/local/bin/cmatrix
        check test -x /usr/bin/cmatrix
        check command -v btop
        # The lock screen: the entry script starts perihelion-lockscreen -f,
        # whose libraries are all there; its PAM stack is login's; swayidle
        # and Super+L are unchanged.
        check test -x /usr/bin/perihelion-lock
        check grep -qx 'exec perihelion-lockscreen -f "\$@"' /usr/bin/perihelion-lock
        check test -x /usr/bin/perihelion-lockscreen
        lock_libs_ok() { ! ldd /usr/bin/perihelion-lockscreen | grep -qF 'not found'; }
        check lock_libs_ok
        check grep -qx 'auth include login' /etc/pam.d/perihelion-lock
        check test -f /etc/pam.d/login
        check rpm -q cairo pango pam rsms-inter-vf-fonts
        # The idle lock is started by perihelion-session-start (the one autostart line).
        check grep -q 'swayidle -w timeout 600 perihelion-lock before-sleep perihelion-lock' /usr/bin/perihelion-session-start
        check grep -rqx 'bind=SUPER,l,spawn,perihelion-lock' /home/tester/.config/mango/
        lock_help_ok() { /usr/bin/perihelion-lockscreen --help 2>&1 | grep -q -- '--daemonize'; }
        check lock_help_ok
        check rpm -q mako pavucontrol blueman swayidle
        check grep -rqx 'bind=SUPER+SHIFT,g,spawn,perihelion-blur' /home/tester/.config/mango/
        check grep -rq 'app_id:^perihelion-float\$' /home/tester/.config/mango/
        check grep -qx 'method = pulse' /home/tester/.config/perihelionbar/cava.conf
        # The input the bar's cava.conf asks for must be one Fedora's cava has
        cava_pulse_ok() { ! timeout 5 cava -p /home/tester/.config/perihelionbar/cava.conf 2>&1 </dev/null | head -c 2000 | grep -q "built without 'pulse'"; }
        check cava_pulse_ok
        # The bar's cava.conf comes from the pinned shell: it sleeps in
        # silence at 30 frames a second, and no copy is kept here.
        check test ! -e "${repo_dir}/system_files/mango/usr/share/perihelion/perihelionbar/cava.conf"
        check grep -qx 'sleep_timer = 1' /home/tester/.config/perihelionbar/cava.conf
        check grep -qx 'framerate = 30' /home/tester/.config/perihelionbar/cava.conf
        check grep -rqx 'source_optional=~/.config/mango/glass.conf' /home/tester/.config/mango/
        check test -f /usr/share/doc/perihelion/perihelionbar.md
        check rpm -q cava
        check grep -q '"position": "top"' /home/tester/.config/perihelionbar/config.json
        check grep -q '"kind": "power"' /home/tester/.config/perihelionbar/config.json
        check test -f /home/tester/.config/fuzzel/fuzzel.ini
        # fastfetch keeps Veyl OS's terminal-color layout; kitty carries the colors
        # The only 24-bit colors are the Fedora logo's: ring pastel blue (#8aadf4),
        # F white. perihelion-theme keeps them whatever the wallpaper's accents.
        ff_veyl_ok() { cmp -s /usr/share/perihelion/fastfetch/config.jsonc /home/tester/.config/fastfetch/config.jsonc &&
            [ "$(grep -c '38;2;' /home/tester/.config/fastfetch/config.jsonc)" = 1 ] &&
            grep -q '"color": { "1": "38;2;138;173;244", "2": "38;2;255;255;255" }' /home/tester/.config/fastfetch/config.jsonc; }
        check ff_veyl_ok
        # What fastfetch really prints with that config: the Fedora logo's ring in
        # #8aadf4 and its F white (checked on the logo alone, no system probing).
        ff_logo_ok() {
            command -v fastfetch >/dev/null 2>&1 || return 0
            out=$(fastfetch -c /home/tester/.config/fastfetch/config.jsonc --pipe false --logo-type builtin \
                --structure Break 2>/dev/null | cat -v) || return 1
            printf '%s' "$out" | grep -q '38;2;138;173;244' &&
                printf '%s' "$out" | grep -q '38;2;255;255;255'
        }
        check ff_logo_ok
        check grep -qx 'globinclude perihelion-colors.conf' /home/tester/.config/kitty/kitty.conf
        # Bar on top, pinned apps in their own dock at the bottom (app drawer first)
        dock_ok() {
            python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); a=d["appearance"]; m=d["modules"]; sys.exit(0 if a["position"]=="top" and not m["center"] and m["left"][0]["kind"]=="distro" and not any(b["command"] in ("perihelion-trash","appdrawer") for b in d["launchers"]) and d["dock"]["enabled"] and d["dock"]["trash"] and d["dock"]["app_drawer"] and d["dock"]["media"] and d["bar"]["enabled"] and not any(e["kind"] in ("launchers","cpu","ram","disk","cpu_temp","pacman") for g in m.values() for e in g) else 1)' /home/tester/.config/perihelionbar/config.json &&
                grep -q 'PERIHELIONBAR_DOCK=1 setsid -f perihelion-bar' /usr/bin/perihelion-bar-start
        }
        check dock_ok
        check test -x /usr/bin/perihelion-trash
        check test -x /usr/bin/perihelion-dock-pin
        # The dock's on/off decision (taken before it touches Wayland, so it
        # can run here): on must not leave, off must. A dock that quit at
        # every start once shipped because nothing ran this.
        dock_start() {  # $1 = true|false (dock.enabled); prints the dock's log
            local h=/tmp/docktest
            rm -rf "${h}"; mkdir -p "${h}/.config/perihelionbar"
            python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["dock"]["enabled"]=(sys.argv[3]=="true"); d["appearance"]["position"]="top"; json.dump(d,open(sys.argv[2],"w"))' \
                /usr/share/perihelion/perihelionbar/config.json "${h}/.config/perihelionbar/config.json" "$1"
            env -u WAYLAND_DISPLAY HOME="${h}" XDG_CONFIG_HOME="${h}/.config" XDG_RUNTIME_DIR=/tmp PERIHELIONBAR_DOCK=1 \
                timeout 5 /usr/bin/perihelion-bar 2>&1 || true
        }
        dock_on_ok() { local out; out=$(dock_start true); [[ "${out}" != *"turned off in Perihelion Settings"* ]]; }
        dock_off_ok() { local out; out=$(dock_start false); [[ "${out}" == *"turned off in Perihelion Settings"* ]]; }
        check dock_on_ok
        check dock_off_ok
        # One dock, ever: with another dock holding dock.lock, a second one
        # leaves instead of stacking up (three docks once shipped).
        singleton_ok() {
            local h=/tmp/locktest out
            rm -rf "${h}"; mkdir -p "${h}/.config/perihelionbar"
            python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["dock"]["enabled"]=True; d["appearance"]["position"]="top"; json.dump(d,open(sys.argv[2],"w"))' \
                /usr/share/perihelion/perihelionbar/config.json "${h}/.config/perihelionbar/config.json"
            ( flock -x 9; sleep 6 ) 9>"${h}/.config/perihelionbar/dock.lock" &
            sleep 0.5
            out=$(env -u WAYLAND_DISPLAY HOME="${h}" XDG_CONFIG_HOME="${h}/.config" XDG_RUNTIME_DIR=/tmp PERIHELIONBAR_DOCK=1 \
                timeout 8 /usr/bin/perihelion-bar 2>&1 || true)
            wait
            [[ "${out}" == *"dock: already running"* ]]
        }
        check singleton_ok
        # The start script never turns the bar into a second dock.
        check grep -q 'exec env -u PERIHELIONBAR_DOCK perihelion-bar' /usr/bin/perihelion-bar-start
        # The bar's power button opens the fuzzel power menu, not the drawer.
        check grep -q 'perihelion-power-menu' /usr/bin/perihelion-bar
        check test -x /usr/libexec/perihelion-system-settings
        check bash -n /usr/libexec/perihelion-system-settings
        check test -f /usr/share/icons/hicolor/scalable/apps/perihelion-trash.svg
        check test -f /usr/share/icons/hicolor/scalable/apps/perihelion-trash-full.svg
        # The app drawer is Quickshell's (Perihelion no longer ships nwg-drawer)
        check rpm -q quickshell
        check grep -q 'quickshell' /usr/bin/appdrawer
        check test -x /usr/bin/perihelionbar-wallpaper
        # Desktop scripts come from the pinned shell (lib.sh's
        # install_shell_files), not from a copy in this repository; byte
        # equality with the pinned files: scripts/check-shell-files.sh.
        check test ! -e "${repo_dir}/system_files/mango/usr/bin/perihelion-wallpaper"
        check test "$(stat -c %a /usr/bin/perihelion-wallpaper)" = 755
        check bash -n /usr/bin/perihelion-wallpaper
        check grep -q 'theme.log' /usr/bin/perihelion-wallpaper
        check test ! -e "${repo_dir}/system_files/mango/usr/bin/perihelion-screenshot"
        check test "$(stat -c %a /usr/bin/perihelion-screenshot)" = 755
        check bash -n /usr/bin/perihelion-screenshot
        # One at a time: with a screenshot already holding the lock, a
        # second press exits without taking one (a stand-in grim records it).
        screenshot_once_ok() {
            local d
            d=$(mktemp -d)
            mkdir "${d}/bin"
            printf '#!/bin/sh\ntouch "%s/grim-ran"\n' "${d}" > "${d}/bin/grim"
            chmod 755 "${d}/bin/grim"
            ( flock -x 9; sleep 3 ) 9>"${d}/perihelion-screenshot.lock" &
            sleep 0.5
            env -i HOME="${d}" XDG_RUNTIME_DIR="${d}" PATH="${d}/bin:/usr/bin:/bin" perihelion-screenshot full || return 1
            wait
            [[ ! -e ${d}/grim-ran ]] || { echo "      a second screenshot ran"; return 1; }
        }
        check screenshot_once_ok
        check test ! -e /usr/bin/nwg-drawer
        check test -f /home/tester/.config/quickshell/appdrawer/shell.qml
        check test -f /home/tester/.config/quickshell/appdrawer/SmoothWheel.qml
        check grep -q 'perihelion-dock-pin' /home/tester/.config/quickshell/appdrawer/Drawer.qml
        check test -f /home/tester/.config/quickshell/appdrawer/favourites.json
        # The icon scan Icons.qml runs from its own folder: shipped, seeded
        # into skel and the tester's home, executable everywhere.
        icon_scan_ok() {
            local f
            for f in /usr/share/perihelion/quickshell/appdrawer/icon-scan.sh \
                /etc/skel/.config/quickshell/appdrawer/icon-scan.sh \
                /home/tester/.config/quickshell/appdrawer/icon-scan.sh; do
                [[ -f ${f} && $(stat -c %a "${f}") == 755 ]] || { echo "      not mode 755: ${f}"; return 1; }
            done
            [[ $(stat -c %U /home/tester/.config/quickshell/appdrawer/icon-scan.sh) == tester ]]
        }
        check icon_scan_ok
        check sh -n /home/tester/.config/quickshell/appdrawer/icon-scan.sh
        # The drawer starts on demand, not at login: perihelion-session-start
        # only notes that appdrawer is there, the first Super+A runs
        # appdrawer, whose cold path starts the Quickshell daemon, and the
        # daemon quits after a while closed.
        drawer_not_at_login() { ! grep -qE '^[[:space:]]*piece appdrawer|appdrawer start' /usr/bin/perihelion-session-start; }
        check drawer_not_at_login
        check grep -q 'on demand: appdrawer' /usr/bin/perihelion-session-start
        # The command starts the drawer daemon on demand: a bare call, or the
        # guarded one that follows a restart (appdrawer, after Flatpak installs).
        check grep -qE '^([[:space:]]*|.*\|\| )launch_daemon$' /usr/bin/appdrawer
        check grep -q 'PERIHELION_DRAWER_IDLE_SEC' /home/tester/.config/quickshell/appdrawer/shell.qml
        check grep -rqx 'bind=SUPER,a,spawn,appdrawer' /home/tester/.config/mango/
        check grep -qx '\~/Pictures/Wallpapers' /home/tester/.config/perihelionbar/wallpaper-dirs
        check grep -qx 'include /etc/xdg/kitty/kitty.conf' /home/tester/.config/kitty/kitty.conf
        check mango -p -c /home/tester/.config/mango/config.conf
        # LYNX SHARE's plugin windows float; its main window stays tiled
        check grep -qxF 'window_rule=is_floating:1,app_id:^LYNX$,title:^(?!\*? ?LYNX SHARE).+' /home/tester/.config/mango/cfg/rules.conf
        # Perihelion Settings' Mango pages: every key a row can write, with
        # its default, parses with this Mango (which rejects a key it doesn't
        # know: the made-up one must fail), so no switch can break the config.
        settings_keys_ok() {
            local f=/tmp/settings-mango-keys.conf
            perihelion-settings --mango-keys > "${f}" 2>/dev/null || return 1
            (( $(wc -l < "${f}") > 150 )) || { echo "only $(wc -l < "${f}") keys"; return 1; }
            mango -p -c "${f}" || return 1
            printf 'perihelion_not_a_mango_key=1\n' > /tmp/bogus-mango.conf
            if mango -p -c /tmp/bogus-mango.conf >/dev/null 2>&1; then
                echo "mango -p accepted an unknown key: this check proves nothing"; return 1
            fi
        }
        check settings_keys_ok
        # Render page: the lines its VRR and Direct scanout rows write
        render_rules_ok() {
            local f=/tmp/settings-render.conf
            printf '%s\n' 'window_rule=vrr_only_fullscreen:1,app_id:.*' \
                'monitor_rule=name:^DP-1$,width:1920,height:1080,refresh:60,x:0,y:0,vrr:1' \
                'env=WLR_SCENE_DISABLE_DIRECT_SCANOUT,1' 'env=WLR_NO_HARDWARE_CURSORS,1' > "${f}"
            mango -p -c "${f}"
        }
        check render_rules_ok
        # Display page: Mango accepts every key its monitor controls write
        # (mode with an exact refresh, scale, transform, a generated ICC
        # profile, HDR with EDID luminance, disable, bit depth); wlr-randr
        # lists the modes; the night light runs wlsunset with the schedule
        # set in Settings, and Mango starts it at login.
        display_rules_ok() {
            local f=/tmp/settings-display.conf
            printf '%s\n' 'monitor_rule=name:DP-1, width:2560, height:1440, refresh:239.960, x:0, y:0, scale:1.25, rr:1, icc:/home/tester/.local/share/perihelion/icc/DP-1.dcip3.icc' \
                'monitor_rule=name:DP-2, width:2560, height:1440, refresh:143.912, x:2048, y:0, hdr:1, hdr_max_lum:1015.6, hdr_max_avg_lum:403.0, hdr_min_lum:0.0123' \
                'monitor_rule=name:HDMI-A-1, x:0, y:1440, disable:1' 'hdr_depth = 1' > "${f}"
            mango -p -c "${f}"
        }
        check display_rules_ok
        check rpm -q wlr-randr wlsunset
        check grep -aq 'Color management' /usr/bin/perihelion-settings
        check grep -q ' perihelion-nightlight$' /usr/bin/perihelion-session-start
        nightlight_ok() {
            local d=/tmp/nl-test/perihelion out
            mkdir -p "${d}"
            printf 'enabled=1\nschedule=manual\nday=6200\nnight=3400\nstart=1290\nend=375\nfollow_sun=0\nlat=41.88\nlon=-87.63\n' > "${d}/nightlight.conf"
            out=$(XDG_CONFIG_HOME=/tmp/nl-test perihelion-nightlight --print)
            [[ ${out} == 'wlsunset -t 3400 -T 6200 -S 06:15 -s 21:30' ]] || { echo "manual: ${out}"; return 1; }
            sed -i 's/follow_sun=0/follow_sun=1/' "${d}/nightlight.conf"
            out=$(XDG_CONFIG_HOME=/tmp/nl-test perihelion-nightlight --print)
            [[ ${out} == 'wlsunset -t 3400 -T 6200 -l 41.88 -L -87.63' ]] || { echo "sun: ${out}"; return 1; }
            # wlsunset itself accepts these options (it stops at once: no compositor)
            wlsunset -h 2>&1 | grep -q -- '-S' || { echo "this wlsunset has no -S"; return 1; }
            # Off: nothing is started
            XDG_CONFIG_HOME=/tmp/nl-none XDG_RUNTIME_DIR=/tmp/nl-test perihelion-nightlight start &&
                [[ ! -e /tmp/nl-test/perihelion-nightlight.pid ]]
        }
        check nightlight_ok
        # X11 apps (Vital and other X11-only software): Mango is built with
        # XWayland and the X server it starts is installed.
        check rpm -q xorg-x11-server-Xwayland
        xwayland_ok() { ldd "$(command -v mango)" > /tmp/mango-ldd && grep -q 'libxcb-icccm' /tmp/mango-ldd; }
        check xwayland_ok
        # VPN: OpenVPN import, and the script that records when a VPN came up
        check rpm -q NetworkManager-openvpn
        check test -x /usr/lib/NetworkManager/dispatcher.d/90-perihelion-vpn
        vpn_since_ok() {
            local u=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
            CONNECTION_UUID=${u} /usr/lib/NetworkManager/dispatcher.d/90-perihelion-vpn tun0 vpn-up &&
                [[ $(cat /run/perihelion/vpn/${u}) -gt 1700000000 ]] &&
                CONNECTION_UUID=${u} /usr/lib/NetworkManager/dispatcher.d/90-perihelion-vpn tun0 vpn-down &&
                [[ ! -e /run/perihelion/vpn/${u} ]]
        }
        check vpn_since_ok
        check test "$(stat -c %U /home/tester/.config/mango/config.conf)" = tester
        check test -f /etc/xdg/xdg-desktop-portal/mango-portals.conf
        ;;
esac
echo "::endgroup::"

# --- perihelion-update on the installed system (docs/updating.md) -----------------------
# An older install is faked, then build/update-system.sh runs exactly as
# `perihelion-update` runs it (fresh checkout, the pinned shell built again).
if [[ ${flavor} == mango ]]; then
    echo "::group::Update rehearsal (perihelion-update)"
    # shipped with every install: the command, its drawer entry, the daily check
    check test -x /usr/bin/perihelion-update
    check test -f /usr/share/applications/perihelion-update.desktop
    check test -L /etc/systemd/user/timers.target.wants/perihelion-update-check.timer
    check test -f /usr/share/doc/perihelion/updating.md
    share=/usr/share/perihelion ff=/home/tester/.config/fastfetch/config.jsonc
    qs=/home/tester/.config/quickshell/appdrawer
    # an older fastfetch default (no logo colors), untouched by its user
    python3 - "${share}/fastfetch/config.jsonc" <<'PYEOF'
import re, sys
p = sys.argv[1]; s = open(p).read()
s2 = re.sub(r',\n[ \t]*"color": \{ "1": "[^"]*", "2": "[^"]*" \}', "", s)
assert s2 != s, "the shipped fastfetch config has no logo colors"
open(p, "w").write(s2)
PYEOF
    install -m644 -o tester -g tester "${share}/fastfetch/config.jsonc" "${ff}"
    install -m644 "${share}/fastfetch/config.jsonc" /etc/skel/.config/fastfetch/config.jsonc
    # an older drawer file, untouched; a missing one; one the user changed
    printf '\n// older\n' >> "${share}/quickshell/appdrawer/Drawer.qml"
    install -m644 -o tester -g tester "${share}/quickshell/appdrawer/Drawer.qml" "${qs}/Drawer.qml"
    rm -f "${qs}/AppTile.qml"
    # (the drawer's QML files end without a newline: start a new line)
    printf '\n// mine\n' >> "${qs}/Theme.qml"
    printf '\n# mine\n' >> /home/tester/.config/kitty/kitty.conf
    printf '\n# admin\n' >> /etc/xdg/kitty/kitty.conf
    printf '#!/bin/sh\necho older\n' > /usr/bin/perihelion-weather
    rm -f /usr/bin/perihelion-update /usr/share/applications/perihelion-update.desktop
    rpm -qa --qf '%{NAME}\n' | sort -u > /tmp/update-pkgs-before
    up_src=$(mktemp -d /var/tmp/perihelion-update-test.XXXXXX)
    cp -R --preserve=mode,timestamps "${repo_dir}/." "${up_src}/"
    rm -rf "${up_src}/.git" "${up_src}/out"
    fake_commit=$(printf 'a%.0s' {1..40})
    pin=$(tr -d '[:space:]' < "${repo_dir}/build/refs/perihelionbar.ref")
    update_ok() {
        PERIHELION_SRC="${up_src}" PERIHELION_COMMIT="${fake_commit}" PERIHELIONBAR_REF_OVERRIDE="${pin}" \
            bash "${up_src}/build/update-system.sh"
    }
    check update_ok
    rpm -qa --qf '%{NAME}\n' | sort -u > /tmp/update-pkgs-after
    check cmp -s /tmp/update-pkgs-before /tmp/update-pkgs-after   # build-only packages removed again
    check cmp -s "${repo_dir}/system_files/common/usr/share/perihelion/fastfetch/config.jsonc" "${share}/fastfetch/config.jsonc"
    check cmp -s "${share}/fastfetch/config.jsonc" "${ff}"   # untouched copy follows the new default
    check test "$(stat -c %U "${ff}")" = tester
    check cmp -s "${share}/fastfetch/config.jsonc" /etc/skel/.config/fastfetch/config.jsonc
    check cmp -s "${share}/quickshell/appdrawer/Drawer.qml" "${qs}/Drawer.qml"
    check test -f "${qs}/AppTile.qml"
    check grep -qx '// mine' "${qs}/Theme.qml"
    check grep -qx '# mine' /home/tester/.config/kitty/kitty.conf
    check grep -qx '# admin' /etc/xdg/kitty/kitty.conf
    check cmp -s "${repo_dir}/system_files/mango/usr/bin/perihelion-weather" /usr/bin/perihelion-weather
    check test -x /usr/bin/perihelion-weather
    check test -x /usr/bin/perihelion-update
    check test -f /usr/share/applications/perihelion-update.desktop
    check test -L /etc/systemd/user/timers.target.wants/perihelion-update-check.timer
    check grep -qx "PERIHELION_COMMIT=${fake_commit}" "${share}/release"
    check grep -qx "PERIHELION_SHELL=${pin}" "${share}/release"
    check grep -qx 'PERIHELION_FLAVOR=mango' "${share}/release"
    check test -s "/var/cache/perihelion/zig/zig-0.17.1.tar.xz"
    check grep -q '"font_path": "/' "${share}/perihelionbar/config.json"
    check grep -q '"font_path": "/' "${share}/perihelionbar/shell.json"
    for bin in perihelion-bar perihelion-shell perihelion-settings perihelion-lockscreen; do
        check test -x "/usr/bin/${bin}"
    done
    # The user command: --help, and --check against the real repository
    # (the fake commit is never GitHub's, so an update is "available": 10).
    check runuser -u tester -- /usr/bin/perihelion-update --help
    update_available() {
        local rc=0
        runuser -u tester -- /usr/bin/perihelion-update --check >/dev/null || rc=$?
        [[ ${rc} -eq 10 ]]
    }
    check update_available
    rm -rf "${up_src}" /tmp/update-pkgs-before /tmp/update-pkgs-after
    echo "::endgroup::"
fi
(( fail == 0 )) || { echo "install rehearsal for ${flavor}: checks failed" >&2; exit 1; }
echo "install rehearsal for ${flavor}: OK"
