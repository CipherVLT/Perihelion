# ONLY for scripts/boot-test.sh (CI's end-to-end boot test). render-ks.sh
# appends this when PERIHELION_KS_TEST=1, and build-iso.sh then refuses any
# output name without "boottest": it erases the whole disk unattended, so it
# must never be on a published ISO.
cmdline
lang en_US.UTF-8
keyboard us
timezone UTC --utc
zerombr
clearpart --all --initlabel
autopart
rootpw --lock
user --name=tester --groups=wheel --password=perihelion-boot-test --plaintext
poweroff

# Report on the second serial port (ttyS1) whether the installed system reached the login
# screen and then the Perihelion session, then power off.
%post --erroronfail --log=/root/perihelion-boottest.log --interpreter=/usr/bin/bash
set -euo pipefail
install -d /usr/local/libexec
cat > /usr/local/libexec/perihelion-boottest <<'SCRIPT'
#!/usr/bin/env bash
set -u
out() { printf 'PERIHELION-BOOTTEST: %s\n' "$*"; }
greeter_pid() { pgrep -u sddm -f '^(\S*/)?sddm-greeter(-qt6)?( |$)' 2>/dev/null | head -n 1; }
out "started $(date -u +%T), up $(cut -d' ' -f1 /proc/uptime)s"
# 1. The login screen: a greeter that runs 20 s without being replaced.
login=FAIL pid="" since=0
for i in $(seq 1 300); do
    p=$(greeter_pid)
    (( i % 15 == 1 )) && out "t=${SECONDS}s sddm=$(systemctl is-active sddm.service) greeter=${p:-none} system=$(systemctl is-system-running)"
    if [[ -n ${p} && ${p} == "${pid}" ]]; then
        (( SECONDS - since >= 20 )) && { login=PASS; break; }
    else
        pid=${p} since=${SECONDS}
    fi
    sleep 1
done
out "default target: $(systemctl get-default)"
out "sddm: $(systemctl is-active sddm.service)  getty@tty1: $(systemctl is-active getty@tty1.service)"
out "greeter display server: $(/usr/libexec/perihelion-greeter-mode)"
out "greeter: $(pgrep -a -u sddm -f '^(\S*/)?sddm-greeter(-qt6)?( |$)' | head -n 1)"
out "display servers: $(pgrep -a -x Xorg; pgrep -a -x weston)"
systemctl --failed --no-legend --plain | sed 's/^/PERIHELION-BOOTTEST: failed unit: /'
journalctl -b -u sddm.service -u perihelion-greeter-watchdog.service --no-pager -n 60 | sed 's/^/PERIHELION-BOOTTEST: | /'
out "LOGIN SCREEN: ${login}"
# 2. The session: log the test user in (SDDM autologin) and wait for Mango,
#    the bar and the shell. A VM without 3D may not run Mango's renderer, so
#    this is reported, and only the login screen decides the result.
session=FAIL
if [[ ${login} == PASS ]]; then
    printf '[Autologin]\nUser=tester\nSession=perihelion.desktop\n' > /etc/sddm.conf.d/99-boottest.conf
    systemctl restart sddm.service
    for _ in $(seq 1 120); do
        if pgrep -u tester -x mango >/dev/null && pgrep -u tester -x perihelion-bar >/dev/null &&
            pgrep -u tester -f '^(\S*/)?perihelion-shell$' >/dev/null; then
            session=PASS
            break
        fi
        sleep 1
    done
    out "session processes: $(pgrep -a -u tester 'mango|perihelion|swaybg' | tr '\n' ';')"
    tail -n 20 /home/tester/.config/perihelionbar-config/logs/perihelion-session-start/trace.log 2>/dev/null | sed 's/^/PERIHELION-BOOTTEST: session | /'
    rm -f /etc/sddm.conf.d/99-boottest.conf
fi
out "SESSION: ${session}"
out "RESULT: ${login}"
sync
systemctl poweroff
SCRIPT
chmod 0755 /usr/local/libexec/perihelion-boottest
cat > /etc/systemd/system/perihelion-boottest.service <<'UNIT'
[Unit]
Description=Perihelion boot test report (test ISOs only)
After=systemd-user-sessions.service

[Service]
# exec: no target waits for it; it polls for the login screen itself.
Type=exec
ExecStart=/usr/local/libexec/perihelion-boottest
# The second serial port: ttyS0 carries the kernel console and a getty,
# whose vhangup() would cut this report off.
StandardOutput=tty
StandardError=tty
TTYPath=/dev/ttyS1
TTYVHangup=no

[Install]
WantedBy=multi-user.target
UNIT
systemctl enable perihelion-boottest.service
# When does /etc/ld.so.cache get the wrong SELinux label? (Dec 2026: etc_t
# on installed systems, no login screen.) Its label and time on every boot:
# before the root is remounted (before Perihelion's fix) and after sysinit.
cat > /usr/local/libexec/perihelion-boottest-ldcache <<'SCRIPT'
#!/bin/sh
o() { printf 'PERIHELION-BOOTTEST: ldcache[%s]: %s\n' "$1" "$2"; }
o "$1" "boot $(cut -c1-8 /proc/sys/kernel/random/boot_id) up $(cut -d' ' -f1 /proc/uptime)s root $(findmnt -no OPTIONS / | cut -d, -f1) autorelabel=$([ -e /.autorelabel ] && echo pending || echo no)"
o "$1" "$(ls -Z --full-time /etc/ld.so.cache 2>&1)"
for l in /usr/sbin/ldconfig /usr/bin/ldconfig /sbin/ldconfig; do [ -e "$l" ] && o "$1" "$(ls -lZ "$l" 2>&1)"; done
o "$1" "/etc/.updated $(stat -c %y /etc/.updated 2>&1); /usr $(stat -c %y /usr)"
exit 0
SCRIPT
chmod 0755 /usr/local/libexec/perihelion-boottest-ldcache
for when in early late; do
    if [ "$when" = early ]; then
        order='After=systemd-fsck-root.service
Before=systemd-remount-fs.service perihelion-ldcache-label-early.service local-fs-pre.target'
        target=local-fs-pre.target
    else
        order='After=ldconfig.service perihelion-ldcache-label.service systemd-remount-fs.service
Before=sysinit.target'
        target=sysinit.target
    fi
    cat > /etc/systemd/system/perihelion-boottest-ldcache-${when}.service <<UNIT
[Unit]
Description=Boot test: /etc/ld.so.cache label (${when})
DefaultDependencies=no
${order}

[Service]
Type=oneshot
ExecStart=/usr/local/libexec/perihelion-boottest-ldcache ${when}
StandardOutput=journal+console

[Install]
WantedBy=${target}
UNIT
    systemctl enable perihelion-boottest-ldcache-${when}.service
done
# If the boot stalls before the reporter starts (no login screen, empty
# report), say why on the main console at 150 s: queued jobs, failed units,
# systemd-remount-fs, SELinux. A timer fires whatever other jobs wait on.
cat > /usr/local/libexec/perihelion-boottest-stall <<'SCRIPT'
#!/bin/sh
o() { sed 's/^/PERIHELION-STALL: /'; }
{
echo "up $(cut -d' ' -f1 /proc/uptime)s system=$(systemctl is-system-running) default=$(systemctl get-default) selinux=$(getenforce 2>&1)"
echo "root: $(findmnt -no OPTIONS /)"
ls -Z --full-time /etc/ld.so.cache
echo "--- jobs"; systemctl list-jobs --no-legend --no-pager | head -n 40
echo "--- failed"; systemctl --failed --no-legend --no-pager
echo "--- sddm"; systemctl status sddm.service --no-pager -n 0 2>&1 | head -n 6
echo "--- systemd-remount-fs"; journalctl -b -u systemd-remount-fs.service --no-pager -o cat 2>&1 | tail -n 15
echo "--- warnings"; journalctl -b -p warning --no-pager -o short-monotonic 2>&1 | grep -v 'audit\[\|avc:' | tail -n 40
} 2>&1 | o
exit 0
SCRIPT
chmod 0755 /usr/local/libexec/perihelion-boottest-stall
cat > /etc/systemd/system/perihelion-boottest-stall.service <<'UNIT'
[Unit]
Description=Boot test: why the boot stalled (test ISOs only)

[Service]
Type=oneshot
ExecStart=/usr/local/libexec/perihelion-boottest-stall
StandardOutput=journal+console
UNIT
cat > /etc/systemd/system/perihelion-boottest-stall.timer <<'UNIT'
[Unit]
Description=Boot test: report a stalled boot at 150 s (test ISOs only)

[Timer]
OnBootSec=150s
AccuracySec=1s

[Install]
WantedBy=timers.target
UNIT
systemctl enable perihelion-boottest-stall.timer
# Which display server the login screen tries first in this test
# (render-ks.sh fills it in; the wayland run exercises the watchdog's switch).
/usr/libexec/perihelion-greeter-mode @TEST_GREETER@
restorecon -RF /usr/local/libexec /etc/systemd/system /etc/sddm.conf.d || true
%end

# Last: what the installer did, on its serial console (CI shows lines marked
# PERIHELION-INSTALL). Dec 2026: the units this file enables never ran on
# the installed system and /etc/ld.so.cache came up labeled etc_t.
%post --nochroot --interpreter=/usr/bin/bash
{
    r=/mnt/sysimage
    echo "glibc: $(rpm -q --root "$r" glibc selinux-policy-targeted 2>&1 | tr '\n' ' ')"
    echo "ld.so.cache: $(ls -Z --full-time "$r/etc/ld.so.cache" 2>&1)"
    echo "installer selinux: $(getenforce 2>&1); target config: $(grep '^SELINUX=' "$r/etc/selinux/config" 2>&1)"
    echo "autorelabel: $(ls -l "$r/.autorelabel" 2>&1)"
    echo "default target: $(readlink "$r/etc/systemd/system/default.target" 2>&1)"
    echo "multi-user wants: $(ls "$r/etc/systemd/system/multi-user.target.wants" 2>&1 | tr '\n' ' ')"
    echo "display-manager: $(readlink "$r/etc/systemd/system/display-manager.service" 2>&1)"
    echo "boottest units: $(ls -l "$r"/etc/systemd/system/perihelion-boottest* 2>&1 | tr '\n' ' ')"
    for f in "$r/root/perihelion-post.log" "$r/root/perihelion-boottest.log"; do
        echo "--- tail of ${f#$r}"; tail -n 25 "$f" 2>&1
    done
    echo "--- %post errors in the installer's log"
    grep -iE 'ks-script|%post|error' /tmp/program.log /tmp/anaconda.log 2>/dev/null | tail -n 25
} 2>&1 | sed 's/^/PERIHELION-INSTALL: /' > /dev/ttyS0
%end
