# Perihelion

A minimal Fedora for gamers and creators, on one tiling desktop:

| Flavor | Compositor | Shell | Notes |
|---|---|---|---|
| **Mango** | mangowm (Terra) | [Perihelion Shell](https://github.com/CipherVLT/perihelion-shell) + swaybg | Veyl OS keybinds, gaps and look translated to Mango |

Earlier versions also had two other flavors; [docs/restoring-flavors.md](docs/restoring-flavors.md)
says how to bring one back from git history.

It starts from Fedora's `@core` and adds only what a desktop needs
to work: network, Bluetooth, firewall, PipeWire audio, Mesa/Vulkan, a login
screen, kitty, Firefox, Strata, gamescope and the tools to build software
from source. No office suite, no
GNOME or KDE app collection.

**Only listed packages.** The kickstart installs with `--exclude-weakdeps`,
so nothing Fedora merely "recommends" comes along, and the installed system
keeps `install_weak_deps=False` in `/etc/dnf/dnf.conf` so later installs stay
lean too. If something seems missing, it was a weak dependency: add it to a
list in `packages/` (or flip that dnf setting).

**Status: pre-alpha, targeting Fedora 45.** Nothing here has been installed
on real hardware yet.

## What it includes

- **Login:** SDDM with the Pixie theme (the login screen runs on Xorg, falling back to Weston on its own; the desktop session is Wayland)
- **Terminal:** kitty. **Browser:** Firefox. **Launcher:** fuzzel, opened by `perihelion-launcher` so its icons follow the icon theme you pick (same as the dock and app drawer)
- **Files:** [Strata](https://github.com/lgse/strata), wired in as the file manager everywhere:
  folders opened from any app, "Show in folder" / "Open containing folder" in Firefox
  (`org.freedesktop.FileManager1`), Open/Save dialogs (the XDG FileChooser portal),
  and the Trash (`trash:///`, via gvfs)
- **Extract any archive from the right-click menu:** Strata unpacks .zip, .7z, .rar,
  .tar and .tar.gz itself; Perihelion adds "Extract here" and "Extract to…" for
  .tar.xz, .tar.bz2, .tar.zst (and .xz, .bz2, .zst files) as two Strata actions
  (Settings → Actions) run by `/usr/libexec/perihelion-extract`. Nothing is overwritten
- **Display settings (Mango):** Perihelion Settings → Display sets each monitor's
  resolution, refresh rate, scale, rotation, bit depth and colour management
  (auto, srgb, dcip3, dp3, adobe, wide, edid, hdr, hdredid), and the night light
  (wlsunset: schedule, temperatures, follow the sun). Changes apply at once
- **DAW plugin windows float (Mango):** LYNX SHARE's plugin editors open as floating
  windows over the DAW instead of being tiled and squashed (`cfg/rules.conf`)
- **No portabled warning on updates:** `systemd-container` is installed so
  `systemd-portabled.service` exists for systemd-udev's update scriptlet
  (it would otherwise print "Unit systemd-portabled.service not found" on
  every update). Nothing in it runs unless you use machinectl, nspawn or
  portablectl
- **Building from source:** git, gcc/g++, make, CMake, Meson/Ninja, pkg-config,
  autotools and patch, so `git clone` + `./build.sh` (or make/cmake/meson) works on a
  fresh install. A project's own `-devel` libraries come from `sudo dnf install`
- **Gaming:** gamescope, Wine 11.21 (Kron4ek's Staging WoW64 build, NTSYNC on) with winetricks, gamemode
  and MangoHud. Steam isn't preinstalled: `sudo dnf install steam` (Terra) or
  `flatpak install flathub com.valvesoftware.Steam`
- **Repos:** Fedora and Terra, plus Flatpak with Flathub already added (`flatpak install flathub <app>`). No RPM Fusion
- Fedora's defaults kept: SELinux enforcing, firewalld on

NVIDIA ISOs are planned for later and are not built yet.

## Time zone

If the installer leaves the system on UTC, Perihelion sets the time zone
from where the machine is (Fedora's geoip, the same service the installer
uses), during the install or at the next boot that's online. A time zone
you picked is never changed. By hand: `sudo timedatectl set-timezone
America/Chicago`, then log out and back in.

## Updating

Fedora's packages: `sudo dnf upgrade`. Perihelion Shell and Perihelion's own
files: `perihelion-update` (or **Update Perihelion** in the app drawer). It
rebuilds the shell, keeps any config you changed, and restarts the bar and
shell in place, with no reinstall or reboot. A daily check notifies you when
there is an update. Details, and the one-time setup for installs from older
ISOs: [docs/updating.md](docs/updating.md), also at
`/usr/share/doc/perihelion/updating.md`.

## Something wrong?

Run `perihelion-doctor --save` and share `~/perihelion-doctor.txt`.

Headset not working (Bluetooth or a USB receiver)? See [docs/audio.md](docs/audio.md).

## Keybinds

Your Veyl OS keybind set: Super+Return terminal,
Super+D launcher, Super+A app drawer, Super+E files, Super+B browser,
Super+O overview, Super+Shift+W wallpaper, Super+Shift+Q
power menu, Super+H every keybind. The full list is under
[Mango: first login](#mango-first-login).

## Look

Adwaita icons, the Bibata Modern Classic cursor at 24 px,
and DejaVu Sans Mono 11 pt in kitty, with kitty in Catppuccin Macchiato.
Change the icons or cursor in `~/.config/gtk-3.0/settings.ini` and
`gtk-4.0/settings.ini` (plus `gsettings set org.gnome.desktop.interface ...`),
and the font in `~/.config/kitty/kitty.conf`.
Qt apps follow qt6ct (Catppuccin Macchiato, Adwaita, DejaVu): run
`qt6ct` to change them.

**Glass.** kitty is see-through by default (Ctrl+Shift+A then M / L for
more or less). On Mango, GTK apps (Files, Settings, dialogs, file pickers)
are frosted glass by default: perihelion-theme makes
only their backgrounds see-through, tinted with the wallpaper theme, so text
stays sharp, and Mango blurs the wallpaper behind them (4 soft passes, a
touch darker and more saturated, cached once per wallpaper). Menus and
popovers stay nearly solid, since Mango doesn't blur behind popups. Turn it
off with Super+G or Perihelion Settings > Window glass. A `gtk.css` of your
own is left alone; put `@import url("perihelion-glass.css");` at its top to
keep the glass.
The Honkers Railway Launcher is always glass; add your own apps with a
window rule (examples in Mango's config).

## If the login screen doesn't appear

The installed system boots to the SDDM login screen. Two safety nets stand
behind it: SDDM restarts a greeter that crashes, and
`perihelion-greeter-watchdog` checks that a login screen actually appeared.
If none is up a minute after boot, it restarts SDDM on the other display
server (Xorg, then Weston's kiosk shell) and keeps that choice when it works.
If neither works, tty1 gets a text login again with a note on screen: log
in there, run `exec perihelion-session` for the desktop, and see
`journalctl -b -u sddm` and `/var/lib/perihelion/greeter/`.
`sudo /usr/libexec/perihelion-greeter-mode wayland` (or `x11`) picks the
login screen's display server by hand.

## Mango: first login

Pick **Perihelion (MangoWM)** on the login screen (it is preselected). The first
login copies Perihelion's Mango config into `~/.config/mango`, with rounded window
corners, or square ones under NVIDIA's proprietary driver. The stock **Mango**
session doesn't, so it starts without the bar and dock. Super is the Windows key.

| Keys | Does |
|---|---|
| Super+Return | Terminal (kitty) |
| Super+D | App launcher (fuzzel) |
| Super+E / Super+B | Files (Strata) / Firefox |
| Super+Q | Close window |
| Super+arrows | Move focus |
| Super+Shift+arrows | Resize (or drag the gap between windows, no key held) |
| Super+Shift+Ctrl+arrows | Swap windows |
| Super+1-9 / Super+Shift+1-9 | Go to / move window to workspace |
| Super+W / Super+F | Floating / fullscreen |
| Super+Shift+Return | Floating terminal, half-size in the bottom-right corner (for showcases) |
| Super+A | App drawer (grid of every app) |
| Super+Shift+W | Wallpaper picker: previews of `~/Pictures/Wallpapers`, search, Random, Bing (today's image), Open folder |
| Super+O / Alt+W | Overview (Mango's own / perihelionbar-shell's with live previews) |
| Super+Shift+Q | Power menu (also the power button on the bar) |
| Ctrl+drag / Alt+right-click | Move / remove a desktop widget (Mango; add them in Perihelion Settings) |
| Super+Shift+G | Blur strength (Mango): normal, strong, soft, off |
| Super+G | Glass mode: frosted GTK windows on/off |
| Super+H | **Every keybind, searchable** |
| Super+Shift+E | Log out |

- Gaps 2 px inside / 4 px outside, 2 px Catppuccin Macchiato blue (`0x8aadf4ff`)
  border on the focused window, see-through blurred kitty.
- Your config: `~/.config/mango/config.conf` (Super+Shift+R reloads it).
  Bar: Perihelion Bar, from [Perihelion Shell](https://github.com/CipherVLT/perihelion-shell),
  `~/.config/perihelionbar/config.json` (Super+Shift+D restarts it). Colors follow the
  wallpaper, in Catppuccin. Guide:
  [docs/perihelionbar.md](docs/perihelionbar.md), also at `/usr/share/doc/perihelion/perihelionbar.md`.
  Launcher: `~/.config/fuzzel/fuzzel.ini`.
- Wallpaper: `perihelion-wallpaper ~/Pictures/some-image.png` (remembered).
  You start with Perihelion's own artwork
  ([credits](branding/wallpapers/CREDITS), also in
  `/usr/share/backgrounds/perihelion/CREDITS`); it is also linked in
  `~/Pictures/Wallpapers`, where the app drawer's Wallpapers tab finds it.
- Something wrong? Run `perihelion-doctor` in a terminal: it checks the
  config, lists missing programs and shows this boot's errors.
  `perihelion-doctor --save` writes it to `~/perihelion-doctor.txt` to share.

## Layout

```
kickstart/base.ks          repos, services, installer settings
kickstart/flavors/*.ks     extra repos per flavor + which package lists it uses (mango.ks)
kickstart/post.ks          the %post steps (copy repo in, run build/*.sh)
packages/*.txt             package lists, one name per line
build/                     scripts run inside the new system during install
system_files/<tree>/       files copied onto / (common, mango)
branding/wallpapers/       Perihelion's artwork, its CREDITS, and which one is the DEFAULT
scripts/                   render-ks.sh, build-iso.sh, verify-iso.sh, patch-grub.py, boot-test.sh, check-packages.sh
branding/anaconda/         installer configuration (product.img): hides the software selection screen
```

To add or remove a package, edit the list in `packages/` and rebuild.

## Download a test ISO

GitHub builds the ISO automatically on every push to `main` that
changes the recipe (and on demand: **Actions → Build ISOs → Run workflow**).
It is attached to the **testing** pre-release under **Releases**, with
a `.sha256` file. Download one, boot it in a VM, install.

**Which build is this?** Every ISO file name ends in the commit it was built
from (`perihelion-mango-20261101-a5f31af.iso`), matching the commit shown on
the release and on GitHub. After installing, check it with:

```sh
cat /usr/share/perihelion/release   # PERIHELION_COMMIT=a5f31af
```

The recipe (config, keybinds, package lists) is fixed when the ISO is built.
The packages themselves (Mango, Firefox, gamescope, ...) download during
installation, so they are always the newest versions in Fedora and Terra.

Pull requests run the same checks and build, but publish nothing and keep no
ISO. A push to `main` replaces the ISO on the release.

## Build an ISO yourself

Building is quick (it repacks Fedora's ISO; no compiling), and works on any
Linux with the tools below, or inside a `fedora:45` container. On Fedora:

```sh
sudo dnf install xorriso mtools squashfs-tools-ng python3 rsync isomd5sum pykickstart

# 1. Check every package exists (Fedora + Terra)
podman run --rm -v "$PWD":/src:Z -w /src registry.fedoraproject.org/fedora:45 \
    scripts/check-packages.sh all

# 2. Wine and winetricks, which the ISO carries (CI fetches them the same way)
scripts/fetch-wine.sh

#    Optional, personal builds only: the Kurzgesagt black-hole wallpapers
#    (free for personal use, so never committed; see NOTICE)
scripts/fetch-wallpapers.sh

# 3. Build: downloads the pinned Fedora 45 Server netinstall ISO,
#    checks its SHA256, then builds
scripts/build-iso.sh --flavor mango --download --output out/perihelion-mango.iso
```

Like dwm-titus, the build only accepts a Fedora ISO whose SHA256 is pinned in
`scripts/fedora-netinst.ref` (currently the Fedora 45 final release, 45-1.4; the
build also checks Fedora's GPG-signed CHECKSUM file). `--input FILE` uses an ISO you already have,
as long as it matches a pinned hash.

Boot the ISO, pick a disk and create your user in the installer, then
install. Packages download during installation, so the machine needs a
network connection. The install log ends up in `/root/perihelion-post.log`.

The ISO can only install Perihelion. Its boot menu has two entries, both
Perihelion (`Install Perihelion`, and the same in basic graphics mode for a
black screen), in all three places Fedora media keep one: the UEFI menu, the
BIOS menu, and the FAT EFI partition a USB stick boots from. Every entry passes
`inst.ks=...:/perihelion.ks`. The installer's software selection screen (the
list of Workstation, KDE and the rest) is hidden by
`branding/anaconda/etc/anaconda/conf.d/90-perihelion.conf`, and the kickstart
carries a complete `%packages` section, so there is nothing to choose.
`scripts/verify-iso.sh` checks all of this on every ISO the build makes, and
CI boots the ISO under UEFI (as a USB stick) and BIOS to prove it.

To read the final kickstart without building: `scripts/render-ks.sh mango`.

## Credits

Perihelion Settings has three sections. **Bar**: appearance,
modules and shortcuts. **Mango**: the compositor's own settings (General, Decoration, Keyboards, Mouse & Touchpad, Binds,
Layouts, Animations, Misc, Render, Cursor, Group, XWayland, OpenGL, Quirks,
then Monitors, rules, Autostart and Environment). X11-only apps run through
XWayland, which Mango always has on; OpenGL holds the NVIDIA switches
(anti-flicker is explicit sync, plus a software cursor). **System**: Network
(Wi-Fi status and VPN: connect, disconnect, import a WireGuard `.conf` or
OpenVPN `.ovpn`, live throughput), Sound (devices, Bluetooth audio, apps and
PipeWire's engine), Bluetooth (scan, pair, connect), Boot, Updates and Login.
`perihelion-settings --page XWayland` opens on a page.

The bar and desktop are [Perihelion Shell](https://github.com/CipherVLT/perihelion-shell) (GPL-3.0),
a native Zig/Wayland desktop (its credits: NOTICE).
The Catppuccin presets come from **Mirrez**'s Catppuccin matugen
package; the palette is [Catppuccin](https://catppuccin.com) (MIT).
The other palettes in Perihelion Settings (about 260, searchable) are
[Event Horizon](https://github.com/Event-Horizon-desktop-environment)'s colour
themes (GPL-3.0), imported as they are; credits for each upstream scheme are in
`/usr/share/perihelion/palettes/NOTICE.md` (Monokai's are left out: it has
no open licence). Your own palette files go in
`~/.local/share/perihelion/palettes/`.
The Super+A app drawer is Perihelion Shell's Quickshell drawer
(right-click an app to pin it to the dock).

Built from pieces of [horizon-forge](https://github.com/CipherVLT/horizon-forge)
and [Veyl OS](https://github.com/CipherVLT/veyl-os). The ISO build approach
is adapted from Chris Titus Tech's
[dwm-titus](https://github.com/ChrisTitusTech/dwm-titus). See [NOTICE](NOTICE)
for every upstream and its license.
