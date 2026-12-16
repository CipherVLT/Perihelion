# Updating an installed Perihelion Linux

Perihelion Linux is Fedora 45 with Perihelion's own layer on top. The two are
updated separately:

| What | How |
|---|---|
| Fedora's packages (kernel, Mesa, Firefox, MangoWM from Terra, …) | `sudo dnf upgrade`, as on any Fedora |
| Perihelion Shell (bar, dock, desktop shell, lock screen, Settings, `perihelion-theme`, the app drawer) and Perihelion's own files | `perihelion-update` |

No reinstall is needed for either.

## `perihelion-update`

Run it in a terminal, or open **Update Perihelion** from the app drawer:

```sh
perihelion-update
```

It asks for your password, then:

1. Fetches the Perihelion repository's `main` branch (git over HTTPS) into a
   new folder in `/var/tmp`.
2. Runs its `build/update-system.sh` as root, which does the same steps the
   ISO's installer does:
   - copies Perihelion's programs and defaults (`system_files/common` and
     `system_files/mango`) to `/usr`;
   - builds Perihelion Shell from source at the commit Perihelion pins in
     `build/refs/perihelionbar.ref` (Zig 0.17.1, signature-checked, kept in
     `/var/cache/perihelion/zig`), and installs it;
   - removes the `-devel` packages it installed for the build again.
3. Refreshes the copies of Perihelion's defaults in your home folder, but
   only the ones you never changed (see below).
4. Restarts the bar, the dock, the desktop shell and the app drawer in your
   running session, and reapplies the wallpaper's colors. No logout or reboot
   is needed.

The build takes a few minutes. Everything is logged to
`/var/log/perihelion-update.log`. If nothing changed since your last update,
it says "Already up to date" and stops.

| Command | What it does |
|---|---|
| `perihelion-update` | Update and restart the shell. |
| `perihelion-update --check` | Only check. Exit 0 means up to date, 10 means an update is available. |
| `perihelion-update --force` | Rebuild even if nothing changed. |
| `perihelion-update --shell main` | Build perihelion-shell's `main` branch instead of the pinned commit (for testing a shell change before it is pinned). |
| `perihelion-update --shell <commit>` | Build that perihelion-shell commit (full 40-character hash). |
| `perihelion-update --branch <name>` | Use that Perihelion branch instead of `main` (for testing a change before it is merged). |
| `perihelion-update --no-restart` | Leave the running bar and shell alone; the new ones start at the next login. |

A user timer, `perihelion-update-check.timer`, checks once a day and shows a
notification when an update is available. It never installs anything. To
turn it off: `systemctl --user disable --now perihelion-update-check.timer`.

## What it changes in your files

- **`/usr`**: Perihelion's files are replaced with the new versions.
- **`/etc`**: only files that don't exist yet are added. A file Perihelion put
  in `/etc` at install time may have been edited since, so it is never
  replaced.
- **Your home folder** (and `/etc/skel` for new accounts): a copy of a
  Perihelion default, such as `~/.config/fastfetch/config.jsonc`,
  `~/.config/kitty/kitty.conf` or the app drawer's QML in
  `~/.config/quickshell/appdrawer`, is replaced only if it is still exactly
  the old default. Any copy you changed is kept, and the log lists it as
  "kept (yours)". A missing app drawer file is put back, because the drawer
  can't run without all of them. Other missing configs are not recreated.
- **Packages**: none are upgraded. Only the temporary build packages come and
  go.

To go back to the default for a file you changed, copy it from
`/usr/share/perihelion`, for example:

```sh
cp /usr/share/perihelion/fastfetch/config.jsonc ~/.config/fastfetch/config.jsonc
```

## The first time, on an install from an older ISO

ISOs built before `perihelion-update` existed don't have it yet. Install it
once, then use it as above:

```sh
curl -fsSL https://raw.githubusercontent.com/CipherVLT/Perihelion/main/system_files/mango/usr/bin/perihelion-update -o /tmp/perihelion-update
sudo install -m755 /tmp/perihelion-update /usr/bin/perihelion-update
perihelion-update
```

That first update also installs the **Update Perihelion** app drawer entry
and the daily check.

## How a shell change reaches installed systems

1. The change is merged into perihelion-shell.
2. A Perihelion pull request moves `build/refs/perihelionbar.ref` to that
   commit. Its CI builds the ISO, rehearses the install and an update
   (`scripts/test-install.sh`), and boot-tests it.
3. Once that is merged, `perihelion-update` on any installed system brings
   it in, and the daily check announces it.

To try a shell change before step 2: `perihelion-update --shell main`.

## Trust

`perihelion-update` runs, as root, the scripts on Perihelion's `main` branch,
the same scripts the ISO runs while it installs. Zig is checked against the
Zig Software Foundation's minisign key, and Fedora packages come from
Fedora's signed repositories, as usual.
