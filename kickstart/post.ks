# Shared %post sections. scripts/render-ks.sh replaces @FLAVOR@.
#
# Logs, on the installed system: /root/perihelion-copy.log and
# /root/perihelion-post.log. Any failure stops the installation with an
# error on screen (--erroronfail) instead of leaving a system that boots to
# a text console.

# The ISO exposes this repository at /run/install/repo/perihelion. Copy it
# into the new system for the chroot steps; it is removed again at the end.
%post --nochroot --erroronfail --log=/mnt/sysimage/root/perihelion-copy.log
set -eu
test -d /run/install/repo/perihelion || { echo "Perihelion files not found on the install media" >&2; exit 1; }
rm -rf /mnt/sysimage/var/tmp/perihelion
cp -a /run/install/repo/perihelion /mnt/sysimage/var/tmp/perihelion
%end

%post --erroronfail --log=/root/perihelion-post.log --interpreter=/usr/bin/bash
set -euo pipefail
# Errors and warnings also go to the installer's console (and its serial
# port), not only to the log inside the new system: a failing step is then
# visible on screen and in CI's boot test.
exec 2> >(tee -a /dev/console >&2)
trap 'echo "[perihelion] %post FAILED (exit $?) at line ${LINENO}: ${BASH_COMMAND}" >&2' ERR
export PERIHELION_SRC=/var/tmp/perihelion
export PERIHELION_FLAVOR=@FLAVOR@
export PERIHELION_IN_INSTALLER=1
echo "[perihelion] %post started $(date -u +%FT%TZ)"
bash "$PERIHELION_SRC/build/common-post.sh"
bash "$PERIHELION_SRC/build/flavor-@FLAVOR@.sh"
# Icon caches after everything that installs icons, then SELinux labels on
# everything %post wrote (see build/lib.sh), then the boot check: the
# install fails here, loudly, if the system would not reach the login screen.
bash -c 'source "$PERIHELION_SRC/build/lib.sh" && refresh_icon_caches && relabel_system && verify_boot_to_login'
rm -rf "$PERIHELION_SRC"
dnf5 clean all
echo "[perihelion] %post finished $(date -u +%FT%TZ)"
%end
