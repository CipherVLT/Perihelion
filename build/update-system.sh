#!/usr/bin/env bash
# Update an installed Perihelion Linux in place: Perihelion Shell (bar,
# dock, shell, lock screen, Settings, perihelion-theme, the app drawer) and
# Perihelion's own files under /usr. Run as root by `perihelion-update`
# (system_files/mango/usr/bin/perihelion-update) from a fresh checkout of
# this repository; see docs/updating.md.
#
#   PERIHELION_SRC              the checkout (required)
#   PERIHELIONBAR_REF_OVERRIDE  shell commit to build instead of the pin in
#                               build/refs/perihelionbar.ref
#   PERIHELION_COMMIT           the checkout's commit, written to
#                               /usr/share/perihelion/release
#
# What it changes, and what it never does:
#   - /usr: system_files/common and system_files/mango (Perihelion's
#     programs and the defaults in /usr/share/perihelion), then the shell
#     built from source exactly as the ISO does (install-perihelionbar.sh).
#   - /etc: only files that don't exist yet. A file Perihelion put there
#     at install time may have been edited since, so it is never replaced.
#   - Home folders and /etc/skel: a copy of a default that nobody changed
#     (still byte-for-byte the old default) follows the new default; any
#     other copy is the user's own and stays (refresh_user_defaults).
#   - Packages: only the build-only -devel packages, installed for the
#     build and removed again (install-perihelionbar.sh). No `dnf upgrade`.
set -euo pipefail
# shellcheck source=build/lib.sh
source "${PERIHELION_SRC:?}/build/lib.sh"

[[ ${EUID} -eq 0 ]] || die "update-system.sh runs as root (use perihelion-update)"
share=/usr/share/perihelion
flavor=$(sed -n 's/^PERIHELION_FLAVOR=//p' "${share}/release" 2>/dev/null || true)
[[ ${flavor:-mango} == mango ]] || die "only the mango flavor can be updated (this is '${flavor}')"
[[ -f "${share}/perihelionbar.ref" ]] || die "${share}/perihelionbar.ref missing: not a Perihelion Linux install"

work=$(mktemp -d /var/tmp/perihelion-update.XXXXXX)
trap 'rm -rf "${work}"' EXIT
old="${work}/old-share"

log "update: from $(sed -n 's/^PERIHELION_COMMIT=//p' "${share}/release" 2>/dev/null || echo unknown)" \
    "(shell $(head -c 7 "${share}/perihelionbar.ref")) to ${PERIHELION_COMMIT:-unknown}"

# The defaults as they were, to tell untouched home copies from edited ones.
cp -R --preserve=mode,timestamps --no-preserve=ownership,context,xattr "${share}" "${old}"

# --- Perihelion's own files ---------------------------------------------------------
for tree in common mango; do
    src="${PERIHELION_SRC}/system_files/${tree}"
    [[ -d "${src}" ]] || die "missing system_files/${tree}"
    # New files, not rewrites in place: a script that is running (the
    # greeter watchdog, perihelion-update itself) keeps reading its old copy.
    while IFS= read -r -d '' f; do
        rel=${f#"${src}"}
        if [[ -L "${f}" ]]; then
            [[ $(readlink "${rel}" 2>/dev/null) == "$(readlink "${f}")" ]] || ln -sfn "$(readlink "${f}")" "${rel}"
            continue
        fi
        cmp -s "${f}" "${rel}" && continue
        install -D -m"$(stat -c %a "${f}")" "${f}" "${rel}"
        log "update: ${rel}"
    done < <(find "${src}/usr" \( -type f -o -type l \) ! -name .gitkeep -print0 2>/dev/null)
    while IFS= read -r -d '' f; do
        rel=${f#"${src}"}
        if [[ ! -e "${rel}" ]]; then
            install -D -m"$(stat -c %a "${f}")" "${f}" "${rel}"
            log "update: added ${rel}"
        fi
    done < <(find "${src}" -path "${src}/usr" -prune -o -type f ! -name .gitkeep -print0)
done
# Programs stay executable (as flavor-mango.sh makes sure at install time).
for dir in usr/bin usr/local/bin usr/libexec; do
    for f in "${PERIHELION_SRC}"/system_files/{common,mango}/"${dir}"/*; do
        if [[ -f "${f}" && -f "/${dir}/${f##*/}" ]]; then
            chmod 0755 "/${dir}/${f##*/}"
        fi
    done
done
set_bar_font
install -Dm644 "${PERIHELION_SRC}/docs/perihelionbar.md" /usr/share/doc/perihelion/perihelionbar.md
install -Dm644 "${PERIHELION_SRC}/docs/updating.md" /usr/share/doc/perihelion/updating.md

# --- Perihelion Shell -----------------------------------------------------------------
export PERIHELION_ZIG_CACHE=/var/cache/perihelion/zig
bash "${PERIHELION_SRC}/build/install-perihelionbar.sh"
# The drawer's (empty) favourites stay the seed for new accounts.
[[ -f "${share}/quickshell/appdrawer/favourites.json" ]] ||
    printf '{ "ids": [] }\n' > "${share}/quickshell/appdrawer/favourites.json"

# Mango's config is only copied to ~/.config/mango at the first login, so a
# config the installed Mango can't parse only affects new accounts: warn.
if command -v mango >/dev/null && ! out=$(mango -p -c "${share}/mango/config.conf" 2>&1); then
    printf '%s\n' "${out}" >&2
    log "update: WARNING: the new Mango config does not parse with $(rpm -q mangowm); new accounts would get it"
fi

# --- Home folders ----------------------------------------------------------------------
refresh_user_defaults "${old}"

# --- Services, caches, labels --------------------------------------------------------
systemctl daemon-reload || true
systemctl --global enable perihelion-update-check.timer >/dev/null 2>&1 || true
refresh_icon_caches
command -v update-desktop-database >/dev/null && update-desktop-database -q /usr/share/applications || true
if command -v restorecon >/dev/null 2>&1; then
    restorecon -RF /usr/bin /usr/local/bin /usr/share/perihelion /usr/share/applications /usr/share/icons \
        /usr/share/doc/perihelion /usr/lib/systemd /etc /var/cache/perihelion 2>/dev/null || true
    while read -r _ home; do
        [[ -d "${home}/.config" ]] && restorecon -RF "${home}/.config" 2>/dev/null || true
    done < <(user_homes)
fi

# --- What is installed now ----------------------------------------------------------
release="${share}/release"
{
    grep -v -E '^PERIHELION_(COMMIT|UPDATED|SHELL)=' "${release}" 2>/dev/null || true
    echo "PERIHELION_COMMIT=${PERIHELION_COMMIT:-unknown}"
    echo "PERIHELION_SHELL=$(cat "${share}/perihelionbar.ref")"
    echo "PERIHELION_UPDATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "${work}/release"
install -m644 "${work}/release" "${release}"
log "update: done (Perihelion ${PERIHELION_COMMIT:0:7}, shell $(head -c 7 "${share}/perihelionbar.ref"))"
